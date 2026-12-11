/**
 * WirelessService — the ISOLATED owner of the tablet's Wi‑Fi LAN mode (v0.2.1).
 *
 * Decoupled from the wired (hdc/USB) path so a wireless bug can never touch the proven pipeline:
 *  - The receiver always keeps a 127.0.0.1 USB listener.
 *  - ON adds a separate listener on the concrete Wi-Fi address; OFF removes only that listener.
 *
 * It also owns the TOFU pairing GATE: a LAN client must be approved (once) by the user before the
 * handshake completes; localhost (hdc/USB) clients are auto-trusted. Persists the on/off choice and
 * the trusted-peer list, and exposes the tablet's Wi‑Fi IPv4 for manual connect. Everything wireless
 * lives under services/wireless/. The wired path knows nothing about this file.
 */
import preferences from '@ohos.data.preferences';
import wifiManager from '@ohos.wifiManager';
import hilog from '@ohos.hilog';
import util from '@ohos.util';
import abilityAccessCtrl from '@ohos.abilityAccessCtrl';
import { PermissionRequestResult } from '@ohos.abilityAccessCtrl';
import { common } from '@kit.AbilityKit';
import { PairingStore, TrustedPeer } from './PairingStore';
import { MdnsAdvertiser } from './MdnsAdvertiser';
import { BleAdvertiser } from './BleAdvertiser';
import { deviceDisplayName, stablePeerId } from '../DeviceIdentity';
import { SecretStore } from './SecretStore';
import { consumeExistingSecret, removeSecretThenForget } from './PairingSecretLifecycle';
import { PairingEnrollmentCommitOwner } from './PairingEnrollmentCommitOwner';
import type {
  EnrollmentCommitToken, EnrollmentPromptTicket,
} from './PairingEnrollmentCommitOwner';
import { PairingRevocationOwner } from './PairingRevocationOwner';
import { PairingEnrollmentCommitRuntime } from './PairingEnrollmentCommitRuntime';
import { SourceCredentialStore } from './SourceCredentialStore';
import { AuthGate, AuthDecision, AuthVerdict } from '../../session/Session';

const STORE: string = 'sc_wireless';
const KEY_ENABLED: string = 'enabled';
const PAIR_TIMEOUT_MS: number = 75000;   // matches portable ScAdmission's first-enrollment deadline

export class WirelessService implements AuthGate {
  private prefs: preferences.Preferences | null = null;
  // Privacy default: OFF — no LAN exposure until the user explicitly opts in.
  private enabledFlag: boolean = false;
  // Wired into the receiver by AppEnvironment. Empty address means stop only the LAN listener.
  private setLanEndpointFn: (address: string) => void = (address: string): void => {};
  private wifiRefreshTimer: number = -1;
  // DHCP can complete seconds AFTER the connection event (slow routers take 2-5s). A single fixed
  // 1s read can therefore see '' and tear the LAN listener down for good — re-read a few times
  // before concluding there really is no address (the ipWatch revives the listener regardless).
  private wifiReadRetries: number = 0;
  private wifiConnectionChanged: (state: number) => void = (state: number): void => {
    if (this.wifiRefreshTimer >= 0) { clearTimeout(this.wifiRefreshTimer); }
    // Publish the transition immediately. Empty means endpoint-unavailable; a same address still
    // represents a new network observation and therefore forces a fresh Rust generation/rebind.
    this.refreshLanEndpoint();
    if (this.enabledFlag && this.wifiIpv4().length === 0) {
      this.wifiReadRetries = 5;
      this.wifiRefreshTimer = setTimeout((): void => { this.refreshAfterWifiChange(); }, 1000);
    }
  };

  private refreshAfterWifiChange(): void {
    this.wifiRefreshTimer = -1;
    if (this.enabledFlag && this.wifiIpv4().length === 0 && this.wifiReadRetries-- > 0) {
      this.wifiRefreshTimer = setTimeout((): void => { this.refreshAfterWifiChange(); }, 1000);
      return;
    }
    this.refreshLanEndpoint();
  }

  // ── TOFU pairing ──
  private pairing: PairingStore;
  // mDNS advertiser — publishes _superconnect._tcp once the socket is listening on the LAN.
  private advertiser: MdnsAdvertiser;
  // BLE advertiser — cross-subnet bootstrap (carries deviceName/ip/port/token over GATT).
  private bleAdvertiser: BleAdvertiser;
  private ctx: common.UIAbilityContext;
  private btGranted: boolean = false;
  // Pairing token carried over BLE; a discovery hint only — it does NOT grant trust (audit M10).
  // Rotated each time wireless is enabled.
  private bleToken: string = '';
  // NOTE: the one stable tablet identity is stablePeerId() (DeviceIdentity) — used by the BLE
  // payload, the mDNS TXT `pid`, and the v2 handshake. The old separate persisted `blePeerId`
  // was written but never read (dead state) and has been removed.
  // Peers the user explicitly rejected THIS app run — silently refused (no re-prompt) until restart
  // or until wireless is re-enabled.
  private sessionDenied: string[] = [];
  // One owner spans the visible prompt, async secure-store commit and any required rollback.
  private enrollment: PairingEnrollmentCommitOwner = new PairingEnrollmentCommitOwner();
  private enrollmentRuntime: PairingEnrollmentCommitRuntime;
  private sourceCredentials: SourceCredentialStore;
  private revocations: PairingRevocationOwner = new PairingRevocationOwner();
  private pendingTimer: number = -1;
  // UI hooks (the page shows/hides the 允许/拒绝 dialog). promptId binds the dialog to its prompt.
  onPairingRequest: ((peerId: string, deviceName: string, promptId: number) => void) | null = null;
  onPairingDismiss: (() => void) | null = null;
  // The port the receiver actually bound (may differ from 8888 if it was occupied). Fired on each
  // (re)listen so the UI can show the real ip:port. 0 until the first listen succeeds.
  private listenPort: number = 0;
  onPortChange: ((port: number) => void) | null = null;
  // Stale-IP auto-refresh: the BLE bootstrap payload + mDNS carry a snapshot of the Wi-Fi IP, so when
  // DHCP reassigns the tablet a new address the Mac would keep dialing the OLD one ("一直连接中"). A
  // light poller REBINDS the LAN listener (which then re-advertises with the real ip:port) whenever
  // the IP changes, so discovery + connectivity self-heal. Observation and advertisement are kept
  // separate: a failed bind must not make the 4s watcher manufacture a new network generation and
  // continuously reset Rust's retry backoff.
  private lastObservedIp: string = '';
  private ipWatchTimer: number = -1;
  onIpChange: ((ip: string) => void) | null = null;   // UI: refresh the shown Wi-Fi IP on a DHCP change

  constructor(ctx: common.UIAbilityContext) {
    this.ctx = ctx;
    this.pairing = new PairingStore(ctx);
    this.enrollmentRuntime = new PairingEnrollmentCommitRuntime(this.pairing, this.enrollment);
    this.sourceCredentials = new SourceCredentialStore(this.pairing);
    this.advertiser = new MdnsAdvertiser(ctx);
    this.bleAdvertiser = new BleAdvertiser();
    try {
      this.prefs = preferences.getPreferencesSync(ctx, { name: STORE });
      this.enabledFlag = this.prefs.getSync(KEY_ENABLED, false) as boolean;
    } catch (e) {
      hilog.warn(0x0, 'SCDIAG', 'wireless prefs load failed %{public}s', JSON.stringify(e));
    }
    if (this.enabledFlag) { this.bleToken = this.gen16Hex(); }   // mint for a persisted-ON start
    try {
      wifiManager.on('wifiConnectionChange', this.wifiConnectionChanged);
    } catch (e) {
      hilog.warn(0x0, 'SCDIAG', 'wifi change listener failed %{public}s', JSON.stringify(e));
    }
  }

  /** AppEnvironment supplies the isolated LAN-listener update action. */
  setLanEndpoint(fn: (address: string) => void): void {
    this.setLanEndpointFn = fn;
    if (this.enabledFlag) { this.startIpWatch(); } else { this.stopIpWatch(); }
    this.refreshLanEndpoint();
  }

  enabled(): boolean { return this.enabledFlag; }

  /**
   * Called by the receiver once the socket is listening. Records the actual bound port (for the UI),
   * and advertises over mDNS with the real device name + actual port. This callback is LAN-only;
   * the fixed loopback listener never reaches WirelessService.
   */
  onLanListening(address: string, port: number): void {
    this.listenPort = port;
    if (this.onPortChange !== null) { this.onPortChange(port); }
    if (this.enabledFlag) {
      this.advertiser.advertise(deviceDisplayName(), port, stablePeerId());
      this.startBle();
      this.startIpWatch();
    } else {
      this.stopIpWatch();
      this.advertiser.unadvertise();
      this.bleAdvertiser.stop();
    }
  }

  /** A core-issued wireless stop removes stale discovery before the replacement bind completes. */
  onLanStopped(): void {
    this.listenPort = 0;
    if (this.onPortChange !== null) { this.onPortChange(0); }
    this.advertiser.unadvertise();
    this.bleAdvertiser.stop();
    if (this.enabledFlag) { this.startIpWatch(); } else { this.stopIpWatch(); }
  }

  /** Poll the Wi-Fi IP and, on a change while wireless is on, REBIND the LAN listener to the new
   *  address (the old socket is bound to a now-dead address — re-advertising alone would keep
   *  publishing an endpoint nothing listens on, which is exactly the "网络切换后连不上" failure).
   *  A successful (re)listen fires onLanListening → advertises the real ip:port (mDNS + BLE) and
   *  updates lastObservedIp; a failed bind is retried only when the Rust lifecycle emits effects.
   *  Cheap: one getIpInfo
   *  read every few seconds; only acts when the address actually changed. Runs whenever wireless is
   *  ON (not gated on listenPort) so a listener torn down by a Wi-Fi dropout revives on return. */
  private startIpWatch(): void {
    if (this.ipWatchTimer >= 0) { return; }
    this.ipWatchTimer = setInterval((): void => { this.checkIpChange(); }, 4000);
  }

  private stopIpWatch(): void {
    if (this.ipWatchTimer >= 0) { clearInterval(this.ipWatchTimer); this.ipWatchTimer = -1; }
    this.lastObservedIp = '';
  }

  private checkIpChange(): void {
    if (!this.enabledFlag) { return; }
    const ip: string = this.wifiIpv4();
    // Wi-Fi LOST its address while we had a live listener (roam dropout, or a wifiConnectionChange
    // event the system dropped): tear the LAN endpoint down PROACTIVELY — the old early-return kept
    // the dead listener + stale mDNS/BLE adverts running, so the Mac kept dialing a ghost address.
    // refreshLanEndpoint() with '' stops the listener and clears lastObservedIp; the watcher then
    // revives everything the moment an address returns (treated as a change below).
    if (ip.length === 0) {
      if (this.lastObservedIp !== '') {
        hilog.info(0x0, 'SCDIAG', 'wifi IP lost → teardown LAN listener (will revive on return)');
        this.refreshLanEndpoint();
      }
      return;
    }
    if (ip === this.lastObservedIp) { return; }   // unchanged
    hilog.info(0x0, 'SCDIAG', 'wifi IP changed → rebind LAN listener %{public}s', ip);
    // Rebind first; advertising happens in onLanListening AFTER the socket is really listening.
    this.refreshLanEndpoint();
    if (this.onIpChange !== null) { this.onIpChange(ip); }   // UI: refresh the shown Wi-Fi IP now
  }

  /** Request BLE permission (once) then advertise the bootstrap payload. mDNS works regardless. */
  private startBle(): void {
    if (this.btGranted) { this.bleAdvertiser.advertise(this.blePayload()); return; }
    try {
      const atm: abilityAccessCtrl.AtManager = abilityAccessCtrl.createAtManager();
      atm.requestPermissionsFromUser(this.ctx, ['ohos.permission.ACCESS_BLUETOOTH'])
        .then((res: PermissionRequestResult): void => {
          const ok: boolean = res.authResults.length > 0 && res.authResults[0] === 0;
          this.btGranted = ok;
          if (ok && this.enabledFlag) {
            this.bleAdvertiser.advertise(this.blePayload());
          } else {
            hilog.warn(0x0, 'SCDIAG', 'BLE permission not granted (mDNS/manual still work)');
          }
        })
        .catch((e: Object): void => { hilog.warn(0x0, 'SCDIAG', 'BLE perm request failed %{public}s', JSON.stringify(e)); });
    } catch (e) {
      hilog.warn(0x0, 'SCDIAG', 'BLE perm manager failed %{public}s', JSON.stringify(e));
    }
  }

  /** The 22-byte BLE advertisement payload: ipv4(4) + port(2, big-endian) + token(8) + peerKey(8). The
   *  Mac reads this straight from the scan (no GATT connect). Token is 16 hex chars → 8 bytes. peerKey is
   *  the first 8 bytes of the stable peerId UUID — the SAME identity the mDNS TXT `pid` carries, so the
   *  Mac can collapse this BLE card and the mDNS card (different LAN IP / different name) into one tablet.
   *  Total 22B + 2B mfr-id header = 24B → fits the 31B BLE advert (flags 3 + 1+1+2+22 = 29). */
  private blePayload(): Uint8Array {
    const buf: Uint8Array = new Uint8Array(22);
    const parts: string[] = this.wifiIpv4().split('.');
    for (let i = 0; i < 4; i++) {
      buf[i] = parts.length === 4 ? (parseInt(parts[i], 10) & 0xff) : 0;
    }
    buf[4] = (this.listenPort >> 8) & 0xff;   // port big-endian
    buf[5] = this.listenPort & 0xff;
    for (let i = 0; i < 8; i++) {              // token: 16 hex chars → 8 bytes
      buf[6 + i] = parseInt(this.bleToken.substring(i * 2, i * 2 + 2), 16) & 0xff;
    }
    const pidHex: string = stablePeerId().split('-').join('');   // 32 hex chars; first 16 = first 8 bytes
    for (let i = 0; i < 8; i++) {
      buf[14 + i] = parseInt(pidHex.substring(i * 2, i * 2 + 2), 16) & 0xff;
    }
    return buf;
  }

  /** A 16-hex-char (8-byte) token for the BLE advert. DEMOTED (audit M10): a discovery hint only — it
   *  no longer grants trust in decide(), so it's never matched against an incoming hello. */
  private gen16Hex(): string {
    return util.generateRandomUUID(false).split('-').join('').substring(0, 16);
  }

  /** The actual bound listen port (0 until the first listen succeeds). Shown in the UI. */
  currentPort(): number { return this.listenPort; }

  setEnabled(v: boolean): void {
    if (v === this.enabledFlag) { return; }
    this.enabledFlag = v;
    if (v) {
      this.sessionDenied = [];                          // re-enabling → fresh prompt for denied peers
      this.bleToken = this.gen16Hex();    // rotate the proximity token per enable
    }
    if (this.prefs !== null) {
      try {
        this.prefs.putSync(KEY_ENABLED, v);
        this.prefs.flush().then((): void => {}).catch((e: Object): void => {
          hilog.warn(0x0, 'SCDIAG', 'wireless prefs flush failed %{public}s', JSON.stringify(e));
        });
      } catch (e) {
        hilog.warn(0x0, 'SCDIAG', 'wireless prefs save failed %{public}s', JSON.stringify(e));
      }
    }
    if (!v) {
      const promptDismissed: boolean = this.enrollment.cancelAll();
      this.clearPairingTimer();
      if (promptDismissed) { this.dismissPairingPrompt(); }
      this.listenPort = 0;
      if (this.onPortChange !== null) { this.onPortChange(0); }
      this.stopIpWatch();
      this.advertiser.unadvertise();
      this.bleAdvertiser.stop();
    } else {
      this.startIpWatch();
    }
    this.refreshLanEndpoint();
  }

  /** Re-evaluate the concrete interface address after a toggle, roam, or DHCP renewal. */
  refreshLanEndpoint(): void {
    const ip: string = this.enabledFlag ? this.wifiIpv4() : '';
    this.lastObservedIp = ip;
    if (ip === '') {
      // The LAN endpoint is going away (Wi-Fi off / wireless disabled): nothing listens anymore.
      // Clear the advertised port + IP snapshot so the watcher treats the NEXT address as a change
      // even when it equals the one we last advertised (the listener must be re-bound, not just
      // re-advertised) — and so the UI stops showing a dead ip:port.
      this.listenPort = 0;
      if (this.onPortChange !== null) { this.onPortChange(0); }
    }
    this.setLanEndpointFn(ip);
  }

  /** The tablet's current Wi‑Fi IPv4 (dotted), or '' if not on Wi‑Fi. Shown for manual connect. */
  wifiIpv4(): string {
    try {
      if (!wifiManager.isWifiActive()) { return ''; }
      const ip: number = wifiManager.getIpInfo().ipAddress;
      if (ip === 0) { return ''; }
      // HarmonyOS returns the IPv4 as a BIG-endian host-order int (raw 0x0A0845B9 = 10.8.69.185),
      // MSB first. (Verified on-device against ifconfig; an earlier little-endian guess reversed it.)
      // No per-call log here — the IP watcher polls this; it logs only on an actual change.
      return `${(ip >> 24) & 0xff}.${(ip >> 16) & 0xff}.${(ip >> 8) & 0xff}.${ip & 0xff}`;
    } catch (e) {
      hilog.warn(0x0, 'SCDIAG', 'wifiIpv4 failed %{public}s', JSON.stringify(e));
      return '';
    }
  }

  // ── Pairing gate ──────────────────────────────────────────────────────────────────────────────

  /**
   * SC-AUTH-v1 trust gate (audit H4) — the decision the Session asks for on `hello`. Returns POLICY
   * only; the crypto + nonce live in the Session. Verdicts:
   *  - Exempt : localhost (hdc/USB) → wired stays auth-free (byte-compatible).
   *  - Steady : a per-pair secret already exists for this Mac → challenge it (no prompt).
   *  - Enroll : no secret → raise the 允许/拒绝 prompt; `approve` resolves to the user's choice, and on
   *             允许 we MINT + STORE a fresh 32-byte secret keyed by this Mac's peerId (settlePending),
   *             so the Session can read it back and seal it into pair_secret.
   *  - Refuse : wireless off, anonymous peer, already session-denied, or a prompt is already in flight.
   *
   * The BLE token is DEMOTED (audit M10): it no longer auto-trusts. A matching token is at most a
   * discovery hint — every unknown wireless peer still requires an explicit 允许 to enroll a secret.
   */
  async decide(peerId: string, deviceName: string, isLocalhost: boolean, ownerId: number, token: string): Promise<AuthDecision> {
    if (isLocalhost) { return { verdict: AuthVerdict.Exempt }; }            // hdc/USB → wired exemption
    if (!this.enabledFlag) { return { verdict: AuthVerdict.Refuse }; }      // wireless off → refuse LAN
    if (peerId === '') { return { verdict: AuthVerdict.Refuse }; }          // can't authenticate an anonymous peer
    if (!this.pairing.available()) { return { verdict: AuthVerdict.Refuse }; }
    const enrollmentRevision: number = this.enrollment.revision();
    const revocationRevision: number = this.revocations.revision();
    if (this.pairing.cleanupRequired(peerId) || this.enrollment.isBusy() ||
        this.revocations.isBusy()) {
      return { verdict: AuthVerdict.Refuse };
    }
    // Steady state requires both the SecretStore credential and its durable visible/revocable record.
    const existing: Uint8Array | null = await SecretStore.secret(peerId);
    // Another decide may have installed a prompt/commit while the secure-store query was pending.
    if (!this.pairing.available() || this.pairing.cleanupRequired(peerId) || this.enrollment.isBusy() ||
        this.revocations.isBusy() || this.enrollment.revision() !== enrollmentRevision ||
        this.revocations.revision() !== revocationRevision) {
      existing?.fill(0);
      return { verdict: AuthVerdict.Refuse };
    }
    if (existing !== null && !this.pairing.isTrusted(peerId)) {
      existing.fill(0);
      try { await this.pairing.rememberCleanupRequired(peerId, deviceName); }
      catch (error) { hilog.warn(0x0, 'SCDIAG', 'invisible credential recovery failed'); }
      return { verdict: AuthVerdict.Refuse };
    }
    if (consumeExistingSecret(existing)) { return { verdict: AuthVerdict.Steady }; }
    if (this.sessionDenied.indexOf(peerId) >= 0) { return { verdict: AuthVerdict.Refuse }; }
    // REFUSE (do NOT supersede) a second unknown peer while a prompt is in flight: superseding would
    // silently re-target the visible dialog to the newcomer and let it ride the user's tap (a hijack,
    // since deviceName is attacker-controlled). The refused peer is NOT denied — it may retry once the
    // current prompt is answered or its connection is cancelled (cancelPairing on disconnect).
    const prompt: EnrollmentPromptTicket | null =
      this.enrollment.beginPrompt(ownerId, peerId, deviceName);
    if (prompt === null) { return { verdict: AuthVerdict.Refuse }; }
    this.pendingTimer = setTimeout((): void => {
      this.pendingTimer = -1;
      if (this.enrollment.cancelPrompt(prompt.generation)) { this.dismissPairingPrompt(); }
    }, PAIR_TIMEOUT_MS);
    try {
      this.onPairingRequest?.(peerId, deviceName, prompt.promptId);
    } catch (error) {
      this.clearPairingTimer();
      this.enrollment.cancelPrompt(prompt.generation);
      this.dismissPairingPrompt();
      return { verdict: AuthVerdict.Refuse };
    }
    return { verdict: AuthVerdict.Enroll, approve: prompt.approve };
  }

  /** The stored per-pair secret for this Mac (null = not enrolled). Read by the Session in steady/auth. */
  async secretFor(peerId: string): Promise<Uint8Array | null> {
    if (!this.pairing.available() || !this.pairing.isTrusted(peerId) ||
        this.pairing.cleanupRequired(peerId) || this.enrollment.isBusy() ||
        this.revocations.isBusy()) { return null; }
    const enrollmentRevision: number = this.enrollment.revision();
    const revocationRevision: number = this.revocations.revision();
    const secret: Uint8Array | null = await SecretStore.secret(peerId);
    if (secret === null) { return null; }
    if (!this.pairing.available() || !this.pairing.isTrusted(peerId) ||
        this.pairing.cleanupRequired(peerId) || this.enrollment.isBusy() ||
        this.revocations.isBusy() || this.enrollment.revision() !== enrollmentRevision ||
        this.revocations.revision() !== revocationRevision) {
      secret.fill(0);
      return null;
    }
    return secret;
  }

  async sourceCredentialFor(peerId: string): Promise<Uint8Array | null> {
    return this.sourceCredentials.existing(peerId);
  }

  async storeSourceCredential(peerId: string, deviceName: string,
                              candidate: Uint8Array): Promise<boolean> {
    return this.sourceCredentials.persist(peerId, deviceName, candidate);
  }

  /**
   * The user tapped 允许 (true) or 拒绝 (false). `promptId` is the id the dialog was shown with — a
   * stale tap (its prompt already settled/replaced) is IGNORED, so a tap can never approve a different
   * peer that took the slot after the dialog was dismissed/re-shown.
   */
  respondPairing(promptId: number, allow: boolean): void {
    if (allow) {
      const commit: EnrollmentCommitToken | null = this.enrollment.allow(promptId);
      if (commit === null) { return; }
      this.clearPairingTimer();
      this.dismissPairingPrompt();
      this.enrollmentRuntime.start(commit);
      return;
    }
    const deniedPeer: string | null = this.enrollment.deny(promptId);
    if (deniedPeer === null) { return; }
    this.clearPairingTimer();
    this.dismissPairingPrompt();
    if (this.sessionDenied.indexOf(deniedPeer) < 0) { this.sessionDenied.push(deniedPeer); }
  }

  /**
   * The owning connection (by transport-assigned clientId — NOT the spoofable peerId) closed/gave up.
   * Only that exact connection can clear its prompt, so a different peer can't cancel a legit prompt.
   * Frees the slot immediately (dialog dismissed) instead of waiting out the 75s timeout.
   */
  cancelPairing(ownerId: number): void {
    if (!this.enrollment.cancelOwner(ownerId)) { return; }
    this.clearPairingTimer();
    this.dismissPairingPrompt();
  }

  /** App teardown: drop any pending prompt + stop advertising (avoid a lingering mDNS/BLE service). */
  dispose(): void {
    this.stopIpWatch();
    const promptDismissed: boolean = this.enrollment.cancelAll();
    this.clearPairingTimer();
    if (promptDismissed) { this.dismissPairingPrompt(); }
    this.advertiser.unadvertise();
    this.bleAdvertiser.stop();
    if (this.wifiRefreshTimer >= 0) {
      clearTimeout(this.wifiRefreshTimer);
      this.wifiRefreshTimer = -1;
    }
    try { wifiManager.off('wifiConnectionChange', this.wifiConnectionChanged); } catch (e) {}
  }

  private clearPairingTimer(): void {
    if (this.pendingTimer >= 0) { clearTimeout(this.pendingTimer); }
    this.pendingTimer = -1;
  }

  private dismissPairingPrompt(): void {
    try { this.onPairingDismiss?.(); }
    catch (error) { hilog.warn(0x0, 'SCDIAG', 'pairing dismiss failed'); }
  }

  // ── Trusted-peer management (UI) ──
  pairedPeers(): TrustedPeer[] { return this.pairing.list(); }
  /** Forget a peer: drop the visible authorization record AND the cryptographic secret (so it must
   *  re-enroll with a fresh 允许 next connect). Without the SecretStore.remove this would leave the
   *  peer silently auto-trusted (steady) despite the UI showing it gone. */
  forgetPeer(peerId: string): Promise<boolean> {
    return this.revocations.run(peerId, async (): Promise<boolean> => {
      const promptDismissed: boolean = this.enrollment.cancelPeer(peerId);
      if (promptDismissed) { this.clearPairingTimer(); this.dismissPairingPrompt(); }
      return await removeSecretThenForget(peerId, SecretStore.remove,
        async (ownedPeerId: string): Promise<void> => {
          await this.pairing.forget(ownedPeerId); this.enrollment.cleanupResolved(ownedPeerId);
        }, (e: Object): void => {
          hilog.warn(0x0, 'SCDIAG', 'secret remove failed %{public}s', JSON.stringify(e));
        });
    });
  }
}
