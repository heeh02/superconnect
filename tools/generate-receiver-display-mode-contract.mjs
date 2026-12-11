#!/usr/bin/env node

import fs from 'node:fs';
import path from 'node:path';
import process from 'node:process';
import { fileURLToPath } from 'node:url';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const relativeManifest = 'ui/receiver-display-mode-v1.json';
const manifest = JSON.parse(fs.readFileSync(path.join(root, relativeManifest), 'utf8'));
if (manifest.schemaVersion !== 2 || manifest.contractId !== 'SC-RECEIVER-DISPLAY-v1' ||
    manifest.authority !== relativeManifest) throw new Error('receiver display contract identity');
const requiredStates = ['idle', 'preview', 'fullscreen'];
if (JSON.stringify(Object.keys(manifest.states)) !== JSON.stringify(requiredStates)) {
  throw new Error('receiver display state set');
}
const expectedPlatforms = ['android', 'harmonyos', 'windows', 'ipados', 'macos'];
if (JSON.stringify(Object.keys(manifest.platformAdoption)) !== JSON.stringify(expectedPlatforms)) {
  throw new Error('receiver display platform set');
}
const interactiveMirror = manifest.desktopInteractiveMirror;
const experienceSemantics = manifest.experienceSemantics;
const expectedCopyKeys = {
  navigation: ['devices', 'settings', 'sendThisDevice', 'receiveScreen'],
  session: ['connect', 'cancel', 'stop', 'disconnect', 'fullscreen', 'exitFullscreen', 'restoreControls'],
  control: ['viewOnly', 'available', 'active', 'paused', 'peerNotReady'],
  endpoint: ['invalidAddress', 'invalidPort'],
  capture: ['cancelled', 'againStart'],
  internal: ['internalTesting'],
};
const expectedSemanticRules = {
  mediaAndControlIndependent: true,
  streamingDoesNotImplyControl: true,
  viewOnlySendsNoInput: true,
  backPreservesSession: true,
  stopEndsSession: true,
  unknownPeerControlReasonIsNotExposed: true,
};
const copyKeyIdentifier = /^[A-Za-z][A-Za-z0-9]*$/;
const manifestCopyKeys = experienceSemantics?.copyKeys;
const manifestCopyKeyEntries = manifestCopyKeys && Object.values(manifestCopyKeys).flat();
if (!manifestCopyKeys || JSON.stringify(Object.keys(manifestCopyKeys)) !== JSON.stringify(Object.keys(expectedCopyKeys)) ||
    Object.values(manifestCopyKeys).some((group) => !Array.isArray(group) ||
      group.some((key) => typeof key !== 'string' || !copyKeyIdentifier.test(key))) ||
    !Array.isArray(manifestCopyKeyEntries) ||
    new Set(manifestCopyKeyEntries).size !== manifestCopyKeyEntries.length) {
  throw new Error('experience semantics copy keys');
}
if (JSON.stringify(manifestCopyKeys) !== JSON.stringify(expectedCopyKeys)) {
  throw new Error('experience semantics required copy keys');
}
const manifestRules = experienceSemantics?.rules;
if (!manifestRules || JSON.stringify(Object.keys(manifestRules)) !== JSON.stringify(Object.keys(expectedSemanticRules)) ||
    Object.values(manifestRules).some((value) => typeof value !== 'boolean')) {
  throw new Error('experience semantics rules');
}
if (JSON.stringify(manifestRules) !== JSON.stringify(expectedSemanticRules)) {
  throw new Error('experience semantics required rules');
}
const copyKeyEntries = Object.values(expectedCopyKeys).flat();
const copyKeyValue = (key) => key;
const semanticRuleEntries = Object.entries(expectedSemanticRules);
const expectedInteractiveCaptureConditions = [
  'explicitOptIn', 'sessionReady', 'recordActive', 'controlNegotiated',
  'sourceConsent', 'osInjectionAvailable', 'presentedGeometryValid', 'focused',
  'contentHitTest',
];
const expectedInteractiveReleaseConditions = [
  'explicitOptInLost', 'sessionNotReady', 'recordInactive', 'controlNotNegotiated',
  'sourceConsentLost', 'osInjectionUnavailable', 'presentedGeometryInvalid',
  'focusLost', 'disconnect', 'revoked',
];
if (!interactiveMirror || interactiveMirror.contractId !== 'SC-DESKTOP-INTERACTIVE-MIRROR-v1' ||
    interactiveMirror.enabled !== true || interactiveMirror.defaultOptIn !== false ||
    interactiveMirror.macosExplicitOptInRequired !== true ||
    JSON.stringify(interactiveMirror.captureConditions) !== JSON.stringify(expectedInteractiveCaptureConditions) ||
    JSON.stringify(interactiveMirror.releaseConditions) !== JSON.stringify(expectedInteractiveReleaseConditions)) {
  throw new Error('desktop interactive mirror policy');
}
if (JSON.stringify(Object.keys(interactiveMirror.adoption)) !== JSON.stringify(expectedPlatforms)) {
  throw new Error('desktop interactive mirror adoption platform set');
}
const interactiveDecisions = new Set(['IMPLEMENT', 'NO_CHANGE', 'NOT_APPLICABLE', 'DEFERRED']);
const interactiveImplementationStatuses = new Set(['IMPLEMENTED', 'PARTIAL', 'PENDING', 'NOT_APPLICABLE']);
const interactiveVerificationStatuses = new Set([
  'NOT_EXECUTED', 'HOST_VERIFIED', 'HOST_VERIFIED_DEVICE_REFRESH_PENDING', 'DEVICE_VERIFIED',
  'SIGNED_DEVICE_VERIFIED', 'STOREFRONT_VERIFIED', 'NOT_APPLICABLE',
]);
for (const [platform, adoption] of Object.entries(interactiveMirror.adoption)) {
  if (!adoption || !interactiveDecisions.has(adoption.decision) ||
      !interactiveImplementationStatuses.has(adoption.implementationStatus) ||
      !interactiveVerificationStatuses.has(adoption.verificationStatus) ||
      typeof adoption.reason !== 'string' || adoption.reason.length === 0) {
    throw new Error(`desktop interactive mirror adoption: ${platform}`);
  }
}
if (JSON.stringify(Object.keys(experienceSemantics.adoption)) !== JSON.stringify(expectedPlatforms)) {
  throw new Error('experience semantics adoption platform set');
}
for (const [platform, adoption] of Object.entries(experienceSemantics.adoption)) {
  if (!adoption || !interactiveDecisions.has(adoption.decision) ||
      !interactiveImplementationStatuses.has(adoption.implementationStatus) ||
      !interactiveVerificationStatuses.has(adoption.verificationStatus) ||
      !Array.isArray(adoption.consumerPaths) || adoption.consumerPaths.length === 0 ||
      typeof adoption.reason !== 'string' || adoption.reason.length === 0) {
    throw new Error(`experience semantics adoption: ${platform}`);
  }
}
const implementationStates = new Set(['IMPLEMENTED', 'PARTIAL', 'PENDING', 'NOT_APPLICABLE']);
const verificationStates = new Set([
  'NOT_EXECUTED', 'HOST_VERIFIED', 'HOST_VERIFIED_DEVICE_REFRESH_PENDING', 'DEVICE_VERIFIED',
  'SIGNED_DEVICE_VERIFIED', 'STOREFRONT_VERIFIED', 'NOT_APPLICABLE',
]);
for (const [platform, adoption] of Object.entries(manifest.platformAdoption)) {
  if (!implementationStates.has(adoption.implementationStatus)) {
    throw new Error(`${platform}.implementationStatus`);
  }
  if (!verificationStates.has(adoption.verificationStatus)) {
    throw new Error(`${platform}.verificationStatus`);
  }
  if ((adoption.implementationStatus === 'PARTIAL' || adoption.implementationStatus === 'PENDING') &&
      (!Array.isArray(adoption.missing) || adoption.missing.length === 0)) {
    throw new Error(`${platform}.missing`);
  }
  if ((adoption.implementationStatus === 'IMPLEMENTED' ||
       adoption.implementationStatus === 'PARTIAL') &&
      (!Array.isArray(adoption.implementationPaths) || adoption.implementationPaths.length === 0)) {
    throw new Error(`${platform}.implementationPaths`);
  }
  if (adoption.implementationStatus === 'NOT_APPLICABLE' &&
      (adoption.verificationStatus !== 'NOT_APPLICABLE' ||
       typeof adoption.reason !== 'string' || adoption.reason.length === 0)) {
    throw new Error(`${platform}.notApplicable`);
  }
}
for (const [name, state] of Object.entries(manifest.states)) {
  for (const field of ['videoVisible', 'workspaceNavigationVisible', 'connectionSettingsReachable',
                       'inputCaptureEnabled', 'immersive']) {
    if (typeof state[field] !== 'boolean') throw new Error(`${name}.${field}`);
  }
}
const g = manifest.geometry;
for (const field of ['defaultPreviewAspect', 'previewMaxWidthFraction', 'previewMaxHeightFraction',
                     'edgeExitRevealDp', 'edgeExitFullLabelMs', 'edgeExitDockDurationMs',
                     'edgeExitDockedAlpha']) {
  if (!Number.isFinite(g[field]) || g[field] <= 0) throw new Error(`geometry.${field}`);
}
if (g.previewMaxWidthFraction >= 1 || g.previewMaxHeightFraction >= 1 ||
    g.edgeExitDockedAlpha >= 1) throw new Error('receiver display bounded fraction');

const kotlinCopyKeys = copyKeyEntries
  .map((key) => `    const val ${key} = "${copyKeyValue(key)}"`)
  .join('\n');
const kotlinRules = semanticRuleEntries
  .map(([key, value]) => `    const val ${key} = ${value}`)
  .join('\n');
const etsCopyKeys = copyKeyEntries
  .map((key) => `  static readonly ${key}: string = '${copyKeyValue(key)}';`)
  .join('\n');
const etsRules = semanticRuleEntries
  .map(([key, value]) => `  static readonly ${key}: boolean = ${value};`)
  .join('\n');
const hppCopyKeys = copyKeyEntries
  .map((key) => `inline constexpr char copyKey${key[0].toUpperCase()}${key.slice(1)}[] = "${copyKeyValue(key)}";`)
  .join('\n');
const hppRules = semanticRuleEntries
  .map(([key, value]) => `inline constexpr bool ${key} = ${value ? 'true' : 'false'};`)
  .join('\n');
const swiftCopyKeys = copyKeyEntries
  .map((key) => `    case ${key} = "${copyKeyValue(key)}"`)
  .join('\n');

const kt = `// Generated from ${relativeManifest}. Do not edit.\n` +
`package com.superconnect.receiver\n\n` +
`internal object ReceiverDisplayModeContract {\n` +
`    const val id = "${manifest.contractId}"\n` +
`    const val defaultPreviewAspect = ${g.defaultPreviewAspect}f\n` +
`    const val previewMaxWidthFraction = ${g.previewMaxWidthFraction}f\n` +
`    const val previewMaxHeightFraction = ${g.previewMaxHeightFraction}f\n` +
`    const val edgeExitRevealDp = ${g.edgeExitRevealDp}\n` +
`    const val edgeExitFullLabelMs = ${g.edgeExitFullLabelMs}L\n` +
`    const val edgeExitDockDurationMs = ${g.edgeExitDockDurationMs}L\n` +
`    const val edgeExitDockedAlpha = ${g.edgeExitDockedAlpha}f\n` +
`}\n\n` +
`internal object ReceiverExperienceCopyKeys {\n` +
`${kotlinCopyKeys}\n` +
`}\n\n` +
`internal object ReceiverExperienceSemantics {\n` +
`${kotlinRules}\n` +
`}\n`;
const ets = `// Generated from ${relativeManifest}. Do not edit.\n` +
`export class ReceiverDisplayModeContract {\n` +
`  static readonly id: string = '${manifest.contractId}';\n` +
`  static readonly defaultPreviewAspect: number = ${g.defaultPreviewAspect};\n` +
`  static readonly previewMaxWidthFraction: number = ${g.previewMaxWidthFraction};\n` +
`  static readonly previewMaxHeightFraction: number = ${g.previewMaxHeightFraction};\n` +
`  static readonly edgeExitReveal: number = ${g.edgeExitRevealDp};\n` +
`  static readonly edgeExitFullLabelMs: number = ${g.edgeExitFullLabelMs};\n` +
`  static readonly edgeExitDockDurationMs: number = ${g.edgeExitDockDurationMs};\n` +
`  static readonly edgeExitDockedAlpha: number = ${g.edgeExitDockedAlpha};\n` +
`}\n\n` +
`export class ReceiverExperienceCopyKeys {\n` +
`${etsCopyKeys}\n` +
`}\n\n` +
`export class ReceiverExperienceSemantics {\n` +
`${etsRules}\n` +
`}\n`;
const hpp = `// Generated from ${relativeManifest}. Do not edit.\n#pragma once\n\n` +
`namespace superconnect::receiver_display {\n` +
`inline constexpr char contractId[] = "${manifest.contractId}";\n` +
`inline constexpr double defaultPreviewAspect = ${g.defaultPreviewAspect};\n` +
`inline constexpr double previewMaxWidthFraction = ${g.previewMaxWidthFraction};\n` +
`inline constexpr double previewMaxHeightFraction = ${g.previewMaxHeightFraction};\n` +
`inline constexpr int edgeExitReveal = ${g.edgeExitRevealDp};\n` +
`inline constexpr int edgeExitFullLabelMs = ${g.edgeExitFullLabelMs};\n` +
`inline constexpr int edgeExitDockDurationMs = ${g.edgeExitDockDurationMs};\n` +
`inline constexpr double edgeExitDockedAlpha = ${g.edgeExitDockedAlpha};\n` +
`${hppCopyKeys}\n` +
`${hppRules}\n` +
`inline constexpr bool desktopInteractiveMirrorEnabled = ${interactiveMirror.enabled ? 'true' : 'false'};\n` +
`inline constexpr bool desktopInteractiveMirrorDefaultOptIn = ${interactiveMirror.defaultOptIn ? 'true' : 'false'};\n` +
`inline constexpr bool canCaptureDesktopInteractiveMirror(\n` +
`    bool explicitOptIn, bool sessionReady, bool recordActive, bool negotiatedControl,\n` +
`    bool sourceConsented, bool injectionAvailable, bool presentedGeometryValid,\n` +
`    bool focused, bool contentHit) {\n` +
`  return desktopInteractiveMirrorEnabled && explicitOptIn && sessionReady && recordActive &&\n` +
`      negotiatedControl && sourceConsented && injectionAvailable && presentedGeometryValid &&\n` +
`      focused && contentHit;\n` +
`}\n` +
`inline constexpr bool requiresInteractiveMirrorRelease(\n` +
`    bool explicitOptIn, bool sessionReady, bool recordActive, bool negotiatedControl,\n` +
`    bool sourceConsented, bool injectionAvailable, bool presentedGeometryValid,\n` +
`    bool focused, bool disconnected, bool revoked) {\n` +
`  return disconnected || revoked || !explicitOptIn || !sessionReady || !recordActive ||\n` +
`      !negotiatedControl || !sourceConsented || !injectionAvailable ||\n` +
`      !presentedGeometryValid || !focused;\n` +
`}\n` +
`}  // namespace superconnect::receiver_display\n`;
const swiftSemanticTypes = (visibility) =>
`\n${visibility} enum ReceiverExperienceCopyKey: String, CaseIterable {\n` +
`${swiftCopyKeys}\n` +
`}\n\n` +
`${visibility} enum ReceiverExperienceSemantics {\n` +
semanticRuleEntries.map(([key, value]) => `    ${visibility} static let ${key} = ${value}\n`).join('') +
`}\n`;

const swift = (visibility, includeInteractiveMirror = false) => `// Generated from ${relativeManifest}. Do not edit.\n` +
`${visibility} enum ReceiverDisplayModeContract {\n` +
`    ${visibility} static let id = "${manifest.contractId}"\n` +
`    ${visibility} static let defaultPreviewAspect = ${g.defaultPreviewAspect}\n` +
`    ${visibility} static let previewMaxWidthFraction = ${g.previewMaxWidthFraction}\n` +
`    ${visibility} static let previewMaxHeightFraction = ${g.previewMaxHeightFraction}\n` +
`    ${visibility} static let edgeExitReveal = ${g.edgeExitRevealDp}\n` +
`    ${visibility} static let edgeExitFullLabelMs = ${g.edgeExitFullLabelMs}\n` +
`    ${visibility} static let edgeExitDockDurationMs = ${g.edgeExitDockDurationMs}\n` +
`    ${visibility} static let edgeExitDockedAlpha = ${g.edgeExitDockedAlpha}\n` +
(includeInteractiveMirror ?
`\n` +
`    // Pure local policy predicates. Native owners perform local release and observe reset/send receipts.\n` +
`    ${visibility} static let desktopInteractiveMirrorEnabled = ${interactiveMirror.enabled}\n` +
`    ${visibility} static let desktopInteractiveMirrorDefaultOptIn = ${interactiveMirror.defaultOptIn}\n` +
`    ${visibility} static let desktopInteractiveMirrorMacOSExplicitOptInRequired = ${interactiveMirror.macosExplicitOptInRequired}\n` +
`\n` +
`    ${visibility} static func canCaptureDesktopInteractiveMirror(\n` +
`        explicitOptIn: Bool,\n` +
`        sessionReady: Bool,\n` +
`        recordActive: Bool,\n` +
`        controlNegotiated: Bool,\n` +
`        sourceConsent: Bool,\n` +
`        osInjectionAvailable: Bool,\n` +
`        presentedGeometryValid: Bool,\n` +
`        focused: Bool,\n` +
`        contentHitTest: Bool\n` +
`    ) -> Bool {\n` +
`        desktopInteractiveMirrorEnabled &&\n` +
`            (!desktopInteractiveMirrorMacOSExplicitOptInRequired || explicitOptIn) &&\n` +
`            sessionReady && recordActive && controlNegotiated && sourceConsent &&\n` +
`            osInjectionAvailable && presentedGeometryValid && focused && contentHitTest\n` +
`    }\n` +
`\n` +
`    ${visibility} static func requiresInteractiveMirrorRelease(\n` +
`        explicitOptIn: Bool,\n` +
`        sessionReady: Bool,\n` +
`        recordActive: Bool,\n` +
`        controlNegotiated: Bool,\n` +
`        sourceConsent: Bool,\n` +
`        osInjectionAvailable: Bool,\n` +
`        presentedGeometryValid: Bool,\n` +
`        focused: Bool,\n` +
`        disconnected: Bool,\n` +
`        revoked: Bool\n` +
`    ) -> Bool {\n` +
`        disconnected || revoked || !explicitOptIn || !sessionReady || !recordActive ||\n` +
`            !controlNegotiated || !sourceConsent || !osInjectionAvailable ||\n` +
`            !presentedGeometryValid || !focused\n` +
`    }\n` : '') +
`}\n` + swiftSemanticTypes(visibility);

const outputs = new Map([
  ['android/app/src/main/kotlin/com/superconnect/receiver/ReceiverDisplayModeContract.generated.kt', kt],
  ['harmony/entry/src/main/ets/ui/ReceiverDisplayModeContract.generated.ets', ets],
  ['ui/generated/windows/receiver_display_mode_contract.generated.hpp', hpp],
  ['ui/generated/ipados/ReceiverDisplayModeContract.generated.swift', swift('internal')],
  ['ui/generated/macos/ReceiverDisplayModeContract.generated.swift', swift('public', true)],
  ['mac/Sources/SuperconnectDesignSystem/ReceiverDisplayModeContract.generated.swift', swift('public', true)],
]);
const check = process.argv.includes('--check');
let mismatches = 0;
for (const [relative, expected] of outputs) {
  const output = path.join(root, relative);
  if (check) {
    if (!fs.existsSync(output) || fs.readFileSync(output, 'utf8') !== expected) {
      console.error(`receiver_display_contract_stale: ${relative}`);
      mismatches += 1;
    }
  } else {
    fs.mkdirSync(path.dirname(output), { recursive: true });
    fs.writeFileSync(output, expected);
    console.log(`generated: ${relative}`);
  }
}
if (mismatches !== 0) process.exit(1);
if (check) console.log(`ok: ${expectedPlatforms.length} platform receiver-display outputs match the shared contract`);
