import { InputRouter } from '../input/InputRouter';
import { KeyboardHandler } from '../input/KeyboardHandler';
import { ConnectionManager } from '../services/ConnectionManager';
import { AppEnvironment, SourceStatusSnapshot } from '../app/AppEnvironment';
import { DisplayMode } from '../models/DisplayMode';
import { StreamInfo } from '../models/StreamInfo';
import { WindowController } from '../services/WindowController';
import { FloatingBall } from '../components/FloatingBall';
import { ControlPanel } from '../ui/ControlPanel';
import { PausedBanner } from '../ui/PausedBanner';
import { WindowedView } from '../ui/WindowedView';
import { ImeCatcher } from '../ui/ImeCatcher';
import { InputOverlay } from '../ui/InputOverlay';
import { InkOverlay } from '../ui/InkOverlay';
import { InkModel } from '../ui/InkModel';
import { FullscreenEdgeHandles } from '../ui/FullscreenEdgeHandles';
import { PairingDialog } from '../ui/PairingDialog';
import { FirstRunHints } from '../ui/FirstRunHints';
import { sourceStateIsInactive } from '../ui/SourceSharePanel';
import { ProductHome } from '../ui/ProductHome';
import { confirmRoleSwitch, confirmAppExit, markFullscreenHintsSeen, productVersion } from '../ui/ProductNavigation';
import { deviceDisplayName } from '../services/DeviceIdentity';
import { Theme } from '../ui/Theme';
import { TrustedPeer } from '../services/wireless/PairingStore';
import { BallGeometry, BallPos } from '../components/BallGeometry';
import { common } from '@kit.AbilityKit';
import preferences from '@ohos.data.preferences';
import hilog from '@ohos.hilog';
import systemDateTime from '@ohos.systemDateTime';
import type { ReceiverPresentationSnapshot } from '../presentation/ReceiverPresentationTypes';
import {
  ReceiverPhase,
  receiverPresentationInitialSnapshot,
} from '../presentation/ReceiverPresentationTypes';
import type { ReceiverProgressSnapshot } from '../services/connection/ReceiverProgress';
import { uiAbilityHostContext } from '../ui/UIAbilityHostContext';
import {
  receiverAspect,
  receiverCopy,
  receiverFullscreen,
  receiverInspector,
  receiverPageLayout,
  receiverStreaming,
  receiverWindowed,
  receiverWindowedHeight,
  receiverWindowedWidth,
} from '../ui/ReceiverPageProjection';
@Entry
@Component
struct Index {
  @State private page: string = 'devices';
  @State private sourceStatus: SourceStatusSnapshot = { state: 'idle', detail: '' };
  @State private listening: boolean = false;
  @State private version: string = '正在读取版本';
  @State private presentation: ReceiverPresentationSnapshot = receiverPresentationInitialSnapshot();
  @State private receiverProgress: ReceiverProgressSnapshot | null = null;
  @State private displayMode: DisplayMode = DisplayMode.Windowed;
  @State isDrawingMode: boolean = false;
  @State private isLowLatency: boolean = false;
  private inkModel: InkModel = new InkModel();
  @State surfaceW: number = 0;
  @State surfaceH: number = 0;
  @State ballX: number = 0;
  @State ballY: number = 0;
  @State private showPanel: boolean = false;
  @State private firstRunHints: boolean = false;
  @State private ballHidden: boolean = false;
  @State private inputDisabled: boolean = true;
  @State private inputAvailable: boolean = false;
  @State private vWidth: number = 0;
  @State private vHeight: number = 0;
  @State private vCodec: string = '';
  @State private wirelessOn: boolean = false;
  @State private wifiIp: string = '';
  @State private pairingVisible: boolean = false;
  @State private pairingName: string = '';
  @State private pairingPromptId: number = 0;
  @State private listenPort: number = 0;
  @State private pairedPeers: TrustedPeer[] = [];
  @StorageLink('scExitFullscreen') @Watch('onExitFsRequest') private exitFsReq: number = 0;
  private kbd: KeyboardHandler | null = null;
  private env: AppEnvironment | null = null;
  private manager: ConnectionManager | null = null;
  private router: InputRouter | null = null;
  private windowCtl: WindowController | null = null;
  private uiPrefs: preferences.Preferences | null = null;
  private receiverProgressLatest: ReceiverProgressSnapshot | null = null;
  private receiverProgressUiAtMs: number = 0;
  private receiverTeardown: Promise<void> | null = null;
  private readonly port: number = 8888;
  private attached: boolean = false;
  private sourceBinding: ((state: string, detail: string) => void) | null = null;
  aboutToAppear(): void {
    this.attached = true;
    productVersion().then((version: string): void => { if (this.attached) { this.version = version; } });
    this.prepareEnvironment();
  }
  aboutToDisappear(): void {
    this.attached = false;
    if (this.env !== null && this.env.onSourceChanged === this.sourceBinding) {
      if (this.pairingVisible) { this.respondPairing(false); }
      this.manager?.setCaptureEnabled(false, 'page_detached');
      this.kbd?.reset();
      if (this.displayMode === DisplayMode.Fullscreen) { this.windowCtl?.exitFullscreen(); }
      this.env.detachView();
    }
    this.sourceBinding = null; this.manager = null; this.env = null;
    this.inputAvailable = false; this.inputDisabled = true;
    this.displayMode = DisplayMode.Windowed;
  }
  private prepareEnvironment(): void {
    if (!this.attached || this.env !== null || this.receiverTeardown !== null) { return; }
    const ctx: common.UIAbilityContext | undefined = uiAbilityHostContext(this.getUIContext().getHostContext());
    if (ctx === undefined) { this.appendLog('UIAbility host context unavailable'); return; }
    if (this.windowCtl === null) {
      this.windowCtl = new WindowController(ctx, (m: string): void => { this.appendLog(m); });
      this.windowCtl.start();
    }
    try { this.uiPrefs = preferences.getPreferencesSync(ctx, { name: 'sc_ui' }); }
    catch (e) { this.appendLog('uiPrefs ' + JSON.stringify(e)); }
    this.env = AppEnvironment.current ?? new AppEnvironment(this.port, ctx);
    this.sourceStatus = { state: this.env.sourceState, detail: this.env.sourceDetail };
    this.env.onSourceChanged = (state: string, detail: string): void => { this.sourceStatus = { state, detail }; };
    this.sourceBinding = this.env.onSourceChanged;
    const mgr: ConnectionManager = this.env.manager;
    this.manager = mgr;
    this.listening = this.env.listening;
    this.presentation = mgr.currentPresentation();
    this.wirelessOn = this.env.wireless.enabled();
    this.wifiIp = this.env.wireless.wifiIpv4();
    this.env.wireless.onPairingRequest = (peerId: string, deviceName: string, promptId: number): void => {
      this.pairingName = deviceName;
      this.pairingPromptId = promptId;
      this.pairingVisible = true;
    };
    this.env.wireless.onPairingDismiss = (): void => { this.pairingVisible = false; };
    this.env.wireless.onPortChange = (port: number): void => { this.listenPort = port; };
    this.env.wireless.onIpChange = (ip: string): void => { this.wifiIp = ip; };
    const p: number = this.env.wireless.currentPort();
    if (p > 0) { this.listenPort = p; }
    mgr.onLog = (msg: string): void => { this.appendLog(msg); };
    mgr.onLowLatency = (on: boolean): void => {   // low-latency mode → local-ink overlay (更跟手)
      this.isLowLatency = on;
      if (!on) { this.inkModel.clear(); }
    };
    mgr.onPresentation = (snapshot: ReceiverPresentationSnapshot): void => {
      if (this.manager !== mgr) { return; }
      this.presentation = snapshot;
      this.inputAvailable = snapshot.generation > 0 && snapshot.showsVideo && mgr.canReturnInput();
      if (!this.inputAvailable && !this.inputDisabled) { this.setInputDisabled(true); }
      if (this.page === 'preview' && !snapshot.showsVideo) { this.navigate('receiver'); }
      if (snapshot.generation <= 0 || (this.receiverProgressLatest !== null &&
          this.receiverProgressLatest.sessionGeneration !== snapshot.generation)) {
        this.receiverProgress = null;
        this.receiverProgressLatest = null;
      }
      if ((snapshot.phase === ReceiverPhase.Failed || snapshot.phase === ReceiverPhase.Idle)
          && this.displayMode === DisplayMode.Fullscreen) {
        this.exitFullscreen();
      }
      if (snapshot.generation === 0) {
        this.inputDisabled = true;
        this.manager?.setCaptureEnabled(false, 'session_closed');
        this.kbd?.reset();
      }
    };
    mgr.onReceiverProgress = (snapshot: ReceiverProgressSnapshot): void => {
      this.receiverProgressLatest = snapshot;
      const nowMs: number = systemDateTime.getUptime(systemDateTime.TimeType.STARTUP);
      if (this.showPanel && nowMs - this.receiverProgressUiAtMs >= 250) {
        this.receiverProgress = snapshot;
        this.receiverProgressUiAtMs = nowMs;
      }
    };
    mgr.onStreamInfo = (info: StreamInfo): void => {
      this.vWidth = info.width; this.vHeight = info.height;
      this.vCodec = info.codec + (info.hdr !== 'off' ? ' · HDR' : '');
    };
    this.kbd = new KeyboardHandler(mgr.sender());
    this.router = new InputRouter(
      mgr.sender(),
      (): number => this.surfaceW,
      (): number => this.surfaceH,
      (): boolean => this.isDrawingMode,
    );
  }
  private stopReceiver(): Promise<void> {
    if (this.receiverTeardown !== null) { return this.receiverTeardown; }
    const teardown: Promise<void> = this.env?.dispose() ?? Promise.resolve();
    this.manager = null;
    this.inputAvailable = false;
    this.inputDisabled = true;
    this.env = null;
    this.listening = false;
    this.receiverTeardown = teardown.then((): void => {
      this.receiverTeardown = null;
      this.prepareEnvironment();
    });
    this.receiverTeardown.catch((): void => { this.appendLog('receiver teardown failed; restart blocked'); });
    return this.receiverTeardown;
  }
  private appendLog(msg: string): void {
    hilog.info(0x0, 'SCDIAG', '%{public}s', msg);
  }

  private enterFullscreen(): void {
    this.displayMode = DisplayMode.Fullscreen;
    this.windowCtl?.enterFullscreen();
    this.manager?.setCaptureEnabled(this.inputAvailable && !this.inputDisabled, 'fullscreen_enter');
    try {
      if (this.uiPrefs !== null && (this.uiPrefs.getSync('seenFullscreenHints', false) as boolean) === false) {
        this.firstRunHints = true;
      }
    } catch (e) { this.appendLog('hints flag ' + JSON.stringify(e)); }
  }

  private dismissFirstRunHints(): void {
    this.firstRunHints = false;
    markFullscreenHintsSeen(this.uiPrefs);
    this.refocusIme();   // the bubble's button took focus → give it back to the IME catcher (#kbd-focus)
  }

  private refocusIme(): void {
    if (!receiverFullscreen(this.presentation, this.displayMode)) { return; }
    setTimeout((): void => {
      if (this.attached && receiverFullscreen(this.presentation, this.displayMode)) {
        focusControl.requestFocus(ImeCatcher.ID);
      }
    }, 50);
  }

  private exitFullscreen(): void {
    this.inputDisabled = true;
    this.manager?.setCaptureEnabled(false, 'fullscreen_exit');
    this.kbd?.reset();
    this.displayMode = DisplayMode.Windowed;
    this.windowCtl?.exitFullscreen();
  }

  private onExitFsRequest(): void {
    if (receiverFullscreen(this.presentation, this.displayMode)) { this.exitFullscreen(); }
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      Column()
        .width('100%').height('100%')
        .backgroundColor(Theme.videoBackdrop)
        .onAreaChange((_o: Area, n: Area) => {
          this.surfaceW = Number(n.width);
          this.surfaceH = Number(n.height);
          if (this.surfaceW <= 0 || this.surfaceH <= 0) { return; }
          // First time → seed at the right edge; afterwards keep it on-screen. Math owned by BallGeometry.
          const p: BallPos = (this.ballX === 0 && this.ballY === 0)
            ? BallGeometry.seed(this.surfaceW, this.surfaceH)
            : BallGeometry.clamp(this.ballX, this.ballY, this.surfaceW, this.surfaceH);
          this.ballX = p.x;
          this.ballY = p.y;
        })

      XComponent({ id: 'sc_surface', type: XComponentType.SURFACE, libraryname: 'superconnect' })
        .onLoad(() => { this.appendLog('XComponent surface loaded'); })
        .width(receiverWindowed(this.presentation, this.displayMode) ?
          receiverWindowedWidth(this.surfaceW, this.surfaceH, receiverAspect(this.vWidth, this.vHeight)) : '100%')
        .height(receiverWindowed(this.presentation, this.displayMode) ?
          receiverWindowedHeight(this.surfaceW, this.surfaceH, receiverAspect(this.vWidth, this.vHeight)) : '100%')
        .borderRadius(receiverWindowed(this.presentation, this.displayMode) ? 14 : 0)

      if (receiverStreaming(this.presentation)) {
        ImeCatcher({ kbd: this.kbd,
          active: receiverFullscreen(this.presentation, this.displayMode) && !this.inputDisabled })
      }

      // ── Fullscreen: input capture + floating ball + control panel ──
      if (receiverFullscreen(this.presentation, this.displayMode)) {
        InputOverlay({ router: this.router, disabled: this.inputDisabled,
                       lowLatency: this.isLowLatency, drawing: this.isDrawingMode, inkModel: this.inkModel })

        if (this.isLowLatency) {
          InkOverlay({ model: this.inkModel })
        }

        if (this.inputAvailable && this.inputDisabled) {
          PausedBanner({ surfaceW: this.surfaceW, onResume: () => { this.setInputDisabled(false); } })
        }

        if (this.surfaceW > 0 && !this.ballHidden) {
          FloatingBall({
            drawing: $isDrawingMode,
            ballX: $ballX,
            ballY: $ballY,
            screenW: this.surfaceW,
            screenH: this.surfaceH,
            onMenu: () => { this.openPanel(); },
          })
        }
        FullscreenEdgeHandles({
          surfaceW: this.surfaceW, surfaceH: this.surfaceH, ballHidden: $ballHidden,
          onRestoreBall: () => { this.ballHidden = false; this.openPanel(); }, onExitFullscreen: () => { this.exitFullscreen(); },
        })
      }

      if (receiverWindowed(this.presentation, this.displayMode)) {
        WindowedView({
          phaseText: receiverCopy(this.presentation).phase,
          headline: receiverCopy(this.presentation).headline,
          controlHint: receiverCopy(this.presentation).controlHint,
          previewWidth: receiverWindowedWidth(this.surfaceW, this.surfaceH,
            receiverAspect(this.vWidth, this.vHeight)),
          previewHeight: receiverWindowedHeight(this.surfaceW, this.surfaceH,
            receiverAspect(this.vWidth, this.vHeight)),
          compact: receiverPageLayout(this.surfaceW, this.surfaceH,
            receiverAspect(this.vWidth, this.vHeight)).compact,
          onEnterFullscreen: () => { this.enterFullscreen(); },
          onOpenPanel: () => { this.openPanel(); },
          onBack: () => { this.navigate('devices'); },
          onStop: () => { this.stopSession(); },
        })
      }

      if (this.page !== 'preview') {
        ProductHome({ page: this.page, environment: this.env,
          sourceState: this.sourceStatus.state, sourceDetail: this.sourceStatus.detail, receiving: receiverStreaming(this.presentation),
          listening: this.listening, headline: receiverCopy(this.presentation).headline,
          wirelessOn: this.wirelessOn, address: this.wifiIp, port: this.listenPort,
          deviceName: deviceDisplayName(), version: this.version,
          onNavigate: (page: string): void => { this.navigate(page); },
          onTask: (page: string): void => { this.selectTask(page); },
          onStop: (): void => { this.stopSession(); },
          onReceive: (): void => { this.beginReceiving(); },
          onWireless: (v: boolean): void => { this.setWireless(v); },
          onControls: (): void => { this.openPanel(); } })
      }
      if (this.showPanel) {
        ControlPanel({
          statusText: receiverCopy(this.presentation).headline,
          phaseText: receiverCopy(this.presentation).phase,
          controlHint: receiverCopy(this.presentation).controlHint,
          inspectorPhase: receiverInspector(this.presentation, this.receiverProgress).phase,
          inspectorAction: receiverInspector(this.presentation, this.receiverProgress).autoAction,
          inspectorEvidence: receiverInspector(this.presentation, this.receiverProgress).evidence,
          inspectorBottleneck: receiverInspector(this.presentation, this.receiverProgress).bottleneck,
          receiverComplete: receiverInspector(this.presentation, this.receiverProgress).receiverComplete,
          decoderSubmitted: receiverInspector(this.presentation, this.receiverProgress).decoderSubmitted,
          decoderOutput: receiverInspector(this.presentation, this.receiverProgress).decoderOutput,
          renderCalled: receiverInspector(this.presentation, this.receiverProgress).renderCalled,
          presented: receiverInspector(this.presentation, this.receiverProgress).presented,
          port: this.listenPort,
          vWidth: this.vWidth,
          vHeight: this.vHeight,
          vCodec: this.vCodec,
          wirelessOn: this.wirelessOn,
          wifiIp: this.wifiIp,
          onToggleWireless: (v: boolean) => { this.setWireless(v); },
          pairedPeers: this.pairedPeers,
          onForgetPeer: (peerId: string) => { this.forgetPeer(peerId); },
          isDrawingMode: $isDrawingMode,
          ballHidden: $ballHidden,
          inputDisabled: this.inputDisabled, inputAvailable: this.inputAvailable,
          showExitFullscreen: receiverFullscreen(this.presentation, this.displayMode),
          onToggleInput: (v: boolean) => { this.setInputDisabled(v); },
          onExitFullscreen: () => { this.exitFullscreen(); },
          onClose: () => { this.showPanel = false; this.refocusIme(); },   // panel buttons stole focus → give it back (#kbd-focus)
          panelWidth: receiverPageLayout(this.surfaceW, this.surfaceH,
            receiverAspect(this.vWidth, this.vHeight)).panelWidth,
          panelHeight: receiverPageLayout(this.surfaceW, this.surfaceH,
            receiverAspect(this.vWidth, this.vHeight)).panelHeight,
        })
      }

      if (this.pairingVisible) {
        PairingDialog({
          deviceName: this.pairingName,
          onAllow: () => { this.respondPairing(true); },
          onDeny: () => { this.respondPairing(false); },
        })
      }

      if (this.firstRunHints && receiverFullscreen(this.presentation, this.displayMode)) {
        Stack({ alignContent: Alignment.Center }) {
          Column()
            .width('100%').height('100%').backgroundColor('#90000000')
            .onClick(() => { this.dismissFirstRunHints(); })   // tap anywhere outside the card to dismiss
          FirstRunHints({ onDismiss: () => { this.dismissFirstRunHints(); } })
        }
        .width('100%').height('100%').zIndex(100)
      }
    }
      .width('100%')
      .height('100%')
  }

  private setInputDisabled(v: boolean): void {
    if (!v && (!this.inputAvailable || this.manager?.canReturnInput() !== true)) { return; }
    this.inputDisabled = v;
    this.manager?.setCaptureEnabled(!v && receiverFullscreen(this.presentation, this.displayMode),
      v ? 'pause' : 'resume');
  }

  private navigate(page: string): void {
    if (this.displayMode === DisplayMode.Fullscreen) { this.exitFullscreen(); }
    this.manager?.setCaptureEnabled(false, 'navigation');
    this.inputDisabled = true;
    this.page = page;
  }

  private selectTask(page: string): void {
    const switching: boolean = page === 'receiver' ? !sourceStateIsInactive(this.sourceStatus.state) : this.listening;
    if (switching) {
      confirmRoleSwitch(this.getUIContext(), (): void => {
        this.endSession().then((): void => { if (this.attached) { this.navigate(page); } })
          .catch((): void => { this.appendLog('switch session failed'); });
      });
    } else { this.navigate(page); }
  }

  private beginReceiving(): void {
    if (this.listening || this.receiverTeardown !== null) { return; }
    this.prepareEnvironment();
    if (this.manager === null) { return; }
    this.manager.start();
    this.listening = true;
    if (this.env !== null) { this.env.listening = true; }
  }

  private stopSession(): void {
    this.endSession().then((): void => { if (this.attached) { this.navigate('devices'); } })
      .catch((): void => { this.appendLog('stop session failed'); });
  }

  private async endSession(): Promise<void> {
    this.exitFullscreen();
    this.sourceStatus = { state: 'idle', detail: '' }; this.presentation = receiverPresentationInitialSnapshot();
    await this.stopReceiver();
  }

  private setWireless(v: boolean): void {
    this.env?.wireless.setEnabled(v);
    this.wirelessOn = v;
    this.wifiIp = this.env?.wireless.wifiIpv4() ?? '';
    this.appendLog('wireless ' + (v ? 'ON' : 'OFF') + (v && this.wifiIp !== '' ? ' ip=' + this.wifiIp : ''));
  }

  private openPanel(): void {
    this.wifiIp = this.env?.wireless.wifiIpv4() ?? '';
    this.pairedPeers = this.env?.wireless.pairedPeers() ?? [];
    this.receiverProgress = this.receiverProgressLatest;
    this.receiverProgressUiAtMs = systemDateTime.getUptime(systemDateTime.TimeType.STARTUP);
    this.showPanel = true;
  }

  private respondPairing(allow: boolean): void {
    this.env?.wireless.respondPairing(this.pairingPromptId, allow);
    this.pairingVisible = false;
  }

  private async forgetPeer(peerId: string): Promise<void> {
    const wireless = this.env?.wireless;
    if (wireless === undefined) { return; }
    try {
      if (!await wireless.forgetPeer(peerId)) { this.appendLog('forgetPeer secure removal failed'); return; }
      this.pairedPeers = wireless.pairedPeers();
    } catch (e) { this.appendLog('forgetPeer ' + JSON.stringify(e)); }
  }

  onBackPress(): boolean {
    if (this.pairingVisible) { this.respondPairing(false); return true; }
    if (this.firstRunHints) { this.dismissFirstRunHints(); return true; }
    if (this.showPanel) { this.showPanel = false; this.refocusIme(); return true; }
    if (this.displayMode === DisplayMode.Fullscreen) { this.exitFullscreen(); return true; }
    if (this.page !== 'devices') { this.navigate('devices'); return true; }
    if (!sourceStateIsInactive(this.sourceStatus.state) || this.listening) {
      confirmAppExit(this.getUIContext(), (): void => {
        this.endSession().then((): void => {
          uiAbilityHostContext(this.getUIContext().getHostContext())?.terminateSelf();
        });
      });
      return true;
    }
    return false;
  }
}
