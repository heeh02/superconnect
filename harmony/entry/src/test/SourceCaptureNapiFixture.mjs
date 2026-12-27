#!/usr/bin/env node
import assert from 'node:assert/strict';
import { existsSync, readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const entry = join(here, '..');
const cpp = join(entry, 'main', 'cpp');
const source = readFileSync(join(cpp, 'SourceCaptureNapi.cpp'), 'utf8');
const calls = readFileSync(join(cpp, 'SourceCaptureCalls.h'), 'utf8');
const bufferCopy = readFileSync(join(cpp, 'SourceCaptureBufferCopy.cpp'), 'utf8');
const sourceOwner = readFileSync(join(entry, 'main', 'ets', 'services', 'connection', 'role',
  'SourceConnectionOwner.ets'), 'utf8');
const eventBridge = readFileSync(join(cpp, 'SourceCaptureNapiEvents.cpp'), 'utf8');
const encoder = readFileSync(join(cpp, 'SourceVideoEncoder.cpp'), 'utf8');
const keyframeNapi = readFileSync(join(cpp, 'SourceKeyframeNapi.cpp'), 'utf8');
const videoSeal = readFileSync(join(cpp, 'SourceVideoSealNapi.cpp'), 'utf8');
const cmake = readFileSync(join(cpp, 'CMakeLists.txt'), 'utf8');
const init = readFileSync(join(cpp, 'napi_init.cpp'), 'utf8');
const declarations = readFileSync(join(cpp, 'types', 'libsuperconnect', 'index.d.ts'), 'utf8');
const secureRuntime = readFileSync(join(entry, 'main', 'ets', 'session',
  'CoreSecureConnectionRuntime.ets'), 'utf8');
const module = readFileSync(join(entry, 'main', 'module.json5'), 'utf8');
const buildProfile = readFileSync(join(entry, '..', '..', 'build-profile.json5'), 'utf8');

// Header inspection is part of the real native-consumer check, but the SDK is an external
// prerequisite and must not be guessed from an old Mac installation. The gate supplies either
// DEVECO_SDK_HOME (the Studio sdk directory) or SC_DEVECO_HOME (the Studio root). Resolve only
// those explicit roots so a missing 5070 SDK is reported as NOT_EXECUTED instead of an unrelated
// ENOENT from /Applications.
function resolveNativeIncludeDir() {
  const candidates = [];
  const sdkHome = process.env.DEVECO_SDK_HOME;
  const studioHome = process.env.SC_DEVECO_HOME;
  if (sdkHome !== undefined && sdkHome !== '') {
    candidates.push(join(sdkHome, 'default', 'openharmony', 'native', 'sysroot', 'usr', 'include'));
    candidates.push(join(sdkHome, 'openharmony', 'native', 'sysroot', 'usr', 'include'));
    candidates.push(join(sdkHome, 'native', 'sysroot', 'usr', 'include'));
  }
  if (studioHome !== undefined && studioHome !== '') {
    candidates.push(join(studioHome, 'sdk', 'default', 'openharmony', 'native', 'sysroot', 'usr', 'include'));
    candidates.push(join(studioHome, 'sdk', 'openharmony', 'native', 'sysroot', 'usr', 'include'));
  }
  for (const candidate of candidates) {
    const requiredHeaders = [
      join(candidate, 'multimedia', 'player_framework', 'native_avscreen_capture_base.h'),
      join(candidate, 'multimedia', 'player_framework', 'native_avscreen_capture.h'),
      join(candidate, 'multimedia', 'player_framework', 'native_avcodec_videoencoder.h'),
      join(candidate, 'native_buffer', 'native_buffer.h'),
    ];
    if (requiredHeaders.every((header) => existsSync(header))) return candidate;
  }
  return null;
}

const sdk = resolveNativeIncludeDir();
const captureHeader = sdk === null ? '' : readFileSync(join(sdk, 'multimedia', 'player_framework',
  'native_avscreen_capture_base.h'), 'utf8');
const captureApiHeader = sdk === null ? '' : readFileSync(join(sdk, 'multimedia', 'player_framework',
  'native_avscreen_capture.h'), 'utf8');
const encoderHeader = sdk === null ? '' : readFileSync(join(sdk, 'multimedia', 'player_framework',
  'native_avcodec_videoencoder.h'), 'utf8');
const nativeBufferHeader = sdk === null ? '' : readFileSync(join(sdk, 'native_buffer',
  'native_buffer.h'), 'utf8');

const compatibleSdk = buildProfile.match(/"compatibleSdkVersion"\s*:\s*"[^()]*\((\d+)\)"/);
assert.ok(compatibleSdk, 'missing compatibleSdkVersion API level');
assert.ok(Number(compatibleSdk[1]) >= 23, 'source capture requires compatible API 23 or newer');

for (const required of [
  '#include <multimedia/player_framework/native_avscreen_capture.h>',
  '#include <multimedia/player_framework/native_avbuffer.h>',
  '#include "SourceVideoEncoder.h"',
  'config.captureMode = OH_CAPTURE_HOME_SCREEN;',
  'config.dataType = OH_ORIGINAL_STREAM;',
  'config.videoInfo.videoCapInfo.videoSource = OH_VIDEO_SOURCE_SURFACE_RGBA;',
  'OH_AVScreenCapture_SetCallback',
  'OH_AVScreenCapture_AcquireVideoBuffer',
  'OH_AVScreenCapture_ReleaseVideoBuffer',
  'OH_NativeBuffer_MapWaitFence',
  'OH_NativeBuffer_MapAndGetConfig',
  'config.width == expectedWidth',
  'config.height == expectedHeight',
  'config.audioInfo.micCapInfo.audioSource = OH_SOURCE_INVALID;',
  'OH_AVScreenCapture_SetMicrophoneEnabled(capture, false)',
  'OH_AVScreenCapture_PresentPicker(capture)',
  'OH_AVScreenCapture_StartScreenCapture(capture)',
  'OH_AVScreenCapture_SetCanvasRotation(capture, true)',
  'OH_AVScreenCapture_StopScreenCapture(capture)',
  'OH_AVScreenCapture_Release(capture)',
  'OH_AVBuffer_GetBufferAttr(buffer, &attr)',
  'OH_AVBuffer_GetAddr',
  'OH_VideoEncoder_CreateByMime',
  'OH_VideoEncoder_RegisterCallback',
  'OH_VideoEncoder_Configure',
  'OH_VideoEncoder_Prepare',
  'OH_VideoEncoder_Start',
  'OH_VideoEncoder_Stop',
  'OH_VideoEncoder_Destroy',
  'AVCODEC_BUFFER_FLAGS_SYNC_FRAME',
  'napi_create_threadsafe_function',
  'napi_create_reference',
  'napi_strict_equals',
  'napi_call_threadsafe_function',
]) assert.match(source + bufferCopy + eventBridge + encoder + keyframeNapi,
  new RegExp(required.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')),
  `missing source-capture contract: ${required}`);

for (const forbidden of [
  'coreSecureConnection',
  'coreRecord',
  'OH_MIC',
  'OH_ALL_PLAYBACK',
  'OH_APP_PLAYBACK',
  'fake frame',
  'synthetic frame',
]) assert.doesNotMatch(source, new RegExp(forbidden, 'i'), `forbidden source behavior: ${forbidden}`);

assert.match(cmake, /SourceCaptureNapi\.cpp/);
assert.match(cmake, /SourceCaptureBufferCopy\.cpp/);
assert.match(cmake, /SourceKeyframeNapi\.cpp/);
assert.match(cmake, /SourceVideoSealNapi\.cpp/);
assert.match(cmake, /SourceCaptureNapiEvents\.cpp/);
assert.match(cmake, /libnative_avscreen_capture\.so/);
assert.match(cmake, /libnative_media_venc\.so/);
assert.match(source, /sc_harmony_source_capture_request_keyframe_v1/);
assert.match(keyframeNapi, /requestSourceKeyframe/);
assert.match(encoder, /OH_MD_KEY_REQUEST_I_FRAME/);
assert.match(encoder, /OH_VideoEncoder_SetParameter/);
assert.match(cmake, /compatible API 23\+/);
assert.match(init, /#include "SourceCaptureNapi\.h"/);
assert.match(init, /RegisterSourceCaptureNapi\(env, exports\);/);
assert.match(init, /compatible API 23\+/);
assert.match(module, /ohos\.permission\.CUSTOM_SCREEN_CAPTURE/);
assert.match(declarations, /startSourceCapture/);
assert.match(declarations, /stopSourceCapture/);
assert.match(declarations, /requestSourceKeyframe/);
assert.match(declarations, /coreSecureConnectionSealVideoAsync/);
assert.match(secureRuntime, /coreSecureConnectionSealVideoAsync/);
for (const required of [
  'napi_create_async_work', 'napi_queue_async_work', 'ExecuteAsyncVideoSeal',
  'superconnect::wire::EncodeVideoMeta', 'sc_secure_connection_seal_frame_v1',
  'owner->Lock()', 'napi_resolve_deferred',
]) assert.match(videoSeal, new RegExp(required.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')),
  `missing native async source seal contract: ${required}`);
assert.match(declarations, /SourceCaptureVideoEvent/);
assert.match(declarations, /SourceCaptureVideoEvent[\s\S]*generation: number/);
assert.match(declarations, /SourceCaptureStateEvent[\s\S]*generation: number/);
assert.match(declarations, /ptsUs/);
assert.match(declarations, /keyframe/);

// Lifecycle regression: a stop/restart reuses the one registered callback, while picker/privacy
// and microphone notifications do not release an active capture. Only terminal SDK states schedule
// asynchronous stop/release.
assert.match(source, /callbackRef_ == nullptr[\s\S]*napi_strict_equals/);
assert.match(source, /case OH_SCREEN_CAPTURE_STATE_MIC_UNAVAILABLE:[\s\S]*return false;/);
assert.match(source, /case OH_SCREEN_CAPTURE_STATE_ENTER_PRIVATE_SCENE:[\s\S]*return false;/);
assert.match(source, /if \(IsTerminalState\(state\)\) ScheduleStop\(capture, generation\);/);
assert.match(source, /generation_ != generation[\s\S]{0,200}stopScheduled_ = true;/);
assert.match(source, /size > kMaxEncodedSampleBytes/);
assert.match(source, /if \(generation != generation_ \|\| tearingDown_[^\n]*!phase_\.accepts\(failure\)/);
assert.match(source, /phase_\.select\(\)[\s\S]*encoder_\.start\([\s\S]*phase_\.startingCapture\(\)/);
assert.ok(source.indexOf('encoder_.start(') > source.indexOf('void HandleSelection('),
  'encoder setup must wait until the picker selects this published generation');
assert.match(source, /if \(event.generation != generation_/);
assert.match(calls, /if \(worker_\.joinable\(\)\) return true;[\s\S]*worker_ = std::thread/);
assert.match(calls, /worker\.swap\(worker_\)[\s\S]*worker\.joinable\(\).*worker\.join\(\)/);
assert.match(source, /stopWorker_\.start\([\s\S]*OH_AVScreenCapture_Create\(\)/);
assert.match(source, /stopWorker_\.shutdown\(\);[\s\S]*calls_\.drain\(\);/);
assert.match(source, /expectedGeneration && generation_ != expectedGeneration/);
assert.match(source, /calls_\.enter\(generation\)[\s\S]*OH_AVScreenCapture_PresentPicker/);
assert.match(source, /calls_\.enter\(generation, true\)[\s\S]*OH_AVScreenCapture_AcquireVideoBuffer/);
assert.doesNotMatch(source + calls, /\.detach\(\)|captureApiMutex_/);
assert.match(encoder, /codec != codec_ \|\| !started_ \|\| generation != generation_/);
assert.doesNotMatch(source, /state != OH_SCREEN_CAPTURE_STATE_STARTED\) ScheduleStop/);
const captureStart = source.indexOf('OH_AVScreenCapture_StartScreenCapture(capture)');
const canvasRotation = source.indexOf('OH_AVScreenCapture_SetCanvasRotation(capture, true)');
assert.ok(captureStart >= 0 && canvasRotation > captureStart,
  'upright canvas rotation must be enabled after native capture starts');
const selectionStart = source.indexOf('void HandleSelection(');
const selectionEnd = source.indexOf('void HandleState(', selectionStart);
assert.ok(selectionStart >= 0 && selectionEnd > selectionStart,
  'source selection lifecycle handler missing');
const selectionHandler = source.slice(selectionStart, selectionEnd);
assert.match(selectionHandler, /calls_\.enter\(generation\)[\s\S]*capture_ != capture[\s\S]*OH_AVScreenCapture_StartScreenCapture/,
  'selection must revalidate capture ownership under the SDK gate before starting');
assert.match(selectionHandler,
  /const bool captureStarted = result == AV_SCREEN_CAPTURE_ERR_OK;/);
assert.match(selectionHandler, /if \(!captureStarted\)[\s\S]*phase_\.failedStart\(\);/,
  'a canvas-rotation failure must retain started state so teardown stops the running capture');
assert.match(encoder, /OH_VideoEncoder_PushInputBuffer/);
assert.match(encoder, /AV_PIXEL_FORMAT_RGBA/);
assert.match(encoder, /annexB/);
assert.match(source, /encoder_\.submit\(std::move\(copy\.bytes\), ptsUs\)/,
  'native capture must transfer its one raw-frame owner into the encoder queue');
assert.doesNotMatch(source, /submit\(copy\.bytes\.data\(\), copy\.bytes\.size\(\)/,
  'native capture must not duplicate the complete RGBA frame before encoding');
assert.match(encoder, /void WipeRawFrame\(std::vector<uint8_t>& bytes\)/);
assert.match(encoder, /volatile uint8_t\* cursor = bytes\.data\(\)/);
assert.match(encoder,
  /evicted = std::move\(pending_\.front\(\)\.bytes\);[\s\S]*WipeRawFrame\(evicted\)/,
  'an evicted raw frame must leave the encoder lock before its storage is wiped');
assert.match(encoder, /WipeRawFrame\(frame\.bytes\);[\s\S]*if \(!usable \|\| pushed != AV_ERR_OK\)/,
  'submitted or failed RGBA input must be wiped before leaving the feed turn');
assert.match(encoder, /AVCODEC_BUFFER_FLAGS_CODEC_DATA/);
assert.match(encoder, /OH_VideoEncoder_FreeOutputBuffer/);
assert.doesNotMatch(source, /OH_ENCODED_STREAM|OH_VIDEO_SOURCE_SURFACE_ES|SetDataCallback/);
assert.match(encoder, /SourceVideoEncoder::stop\(\)[\s\S]*codec_ = nullptr;[\s\S]*calls_\.drain\(\)[\s\S]*OH_VideoEncoder_Destroy/);
assert.doesNotMatch(encoder, /codecApiMutex_/);
assert.match(encoder, /calls_\.enter\(generation\)[\s\S]*OH_VideoEncoder_Start\(local\)/);
assert.match(encoder, /SourceVideoEncoder::feed\(\)[\s\S]*calls_\.enter\(generation\)[\s\S]*OH_VideoEncoder_PushInputBuffer/);
assert.match(encoder, /EncodedCallback failureCallback = nullptr/);
assert.match(encoder, /failureCode = usable \? pushed : AV_ERR_INVALID_VAL/);
assert.match(encoder,
  /failureCallback\(nullptr, 0, 0, false, failureGeneration, failureCode, failureContext\)/);
assert.match(encoder, /SourceVideoEncoder::onNewOutputBuffer[\s\S]*calls_\.enter\(generation\)[\s\S]*OH_VideoEncoder_FreeOutputBuffer/);
assert.match(encoder, /accessUnit_\.annexB\([\s\S]*OH_VideoEncoder_FreeOutputBuffer[\s\S]*Result::Invalid[\s\S]*onError\(codec/);
assert.match(encoder, /codec != codec_|codec == codec_/);
if (sdk !== null) {
  for (const required of ['OH_VIDEO_SOURCE_SURFACE_RGBA', 'OH_ORIGINAL_STREAM'])
    assert.match(captureHeader, new RegExp(required.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')),
    `installed capture SDK lacks ${required}`);
  for (const required of ['OH_AVScreenCapture_AcquireVideoBuffer', 'OH_AVScreenCapture_ReleaseVideoBuffer',
    'OH_AVScreenCapture_SetCanvasRotation'])
    assert.match(captureApiHeader, new RegExp(required.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')),
    `installed capture SDK lacks ${required}`);
  for (const required of [
    'OH_VideoEncoder_CreateByMime', 'OH_VideoEncoder_RegisterCallback',
    'OH_VideoEncoder_PushInputBuffer', 'OH_VideoEncoder_FreeOutputBuffer',
  ]) assert.match(encoderHeader, new RegExp(required.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')),
    `installed encoder SDK lacks ${required}`);
  for (const required of ['OH_NativeBuffer_MapWaitFence', 'OH_NativeBuffer_MapAndGetConfig',
    'OH_NativeBuffer_Unmap']) assert.match(nativeBufferHeader,
    new RegExp(required.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')),
    `installed native-buffer SDK lacks ${required}`);
}
assert.match(source, /uint64_t generation/);
assert.match(source, /event\.generation = generation_/);
assert.match(eventBridge, /SetDouble\(env, object, "generation"/);

// The native error callback is terminal too: SourceConnectionOwner must stop capture, session and
// TCP so the user can start a fresh generation instead of being left permanently active.
const stateStart = sourceOwner.indexOf("if (event.type === 'state')");
const stateEnd = sourceOwner.indexOf('const bytes:', stateStart);
assert.ok(stateStart >= 0 && stateEnd > stateStart, 'source state handler missing');
const stateHandler = sourceOwner.slice(stateStart, stateEnd);
assert.match(stateHandler, /event\.state === 'error'/);
assert.match(stateHandler, /屏幕共享失败，系统错误码 ' \+ event\.errorCode/);
assert.match(stateHandler, /screen capture state=' \+ event\.code/);
assert.match(stateHandler, /this\.captureActive = false;/);
assert.match(stateHandler, /this\.stop\(\)/);

// Teardown regression: a terminal callback fences a restart until the old capture has been
// released and its retained stopped fact is queued. Terminal/error events displace video or a
// nonterminal state when the bounded queue is full.
assert.match(source, /capture_ != nullptr \|\| tearingDown_ \|\| shuttingDown_/);
const layoutFailure = source.indexOf(
  'HandleEncoded(nullptr, 0, ptsUs, false, generation, copy.errorCode)');
const captureBufferRelease = source.lastIndexOf(
  'OH_AVScreenCapture_ReleaseVideoBuffer(capture);', layoutFailure);
assert.ok(captureBufferRelease >= 0 && layoutFailure > captureBufferRelease,
  'invalid native capture layout must release the system buffer before terminal cleanup');
assert.match(source, /bool tearingDown_ = false;/);
assert.match(source, /event\.terminal = terminal;/);
assert.match(source, /QueueState\("stopped", 0, result, true\)/);
assert.match(source, /if \(!event\.terminal\) return false;/);
assert.match(source, /events_\.pop_front\(\)/);
const stoppedQueued = source.indexOf('QueueState("stopped", 0, result, true)');
const fenceReleased = source.indexOf('tearingDown_ = false;', stoppedQueued);
assert.ok(stoppedQueued >= 0 && fenceReleased > stoppedQueued,
  'stopped event must be queued before teardown fence release');

if (sdk === null) {
  process.stderr.write('harmony_source_capture_sdk_not_executed: current native headers unavailable; '
    + 'set DEVECO_SDK_HOME or SC_DEVECO_HOME to a verified DevEco installation\n');
  process.exitCode = 73;
} else {
  process.stdout.write('PASS: Harmony source capture API, consent, H264, restart and lifecycle fixture\n');
}
