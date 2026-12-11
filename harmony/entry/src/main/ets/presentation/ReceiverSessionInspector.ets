import type { ReceiverProgressSnapshot } from '../services/connection/ReceiverProgress';
import { ReceiverBottleneckStage } from '../services/connection/ReceiverProgress';
import type { ReceiverPresentationSnapshot } from './ReceiverPresentationTypes';
import { PresentationAutoAction, ReceiverPhase } from './ReceiverPresentationTypes';

/** Read-only copy for the Harmony control panel. It never feeds a runtime decision. */
export interface ReceiverSessionInspectorCopy {
  phase: string;
  autoAction: string;
  evidence: string;
  bottleneck: string;
  receiverComplete: string;
  decoderSubmitted: string;
  decoderOutput: string;
  renderCalled: string;
  presented: string;
}

/**
 * Projects typed presentation and receiver-progress snapshots into user-facing diagnostics.
 * A generation mismatch is intentionally treated as no evidence, so a replaced session cannot
 * inherit counters from the previous decoder. Harmony does not currently expose trustworthy
 * per-frame scanout evidence; Presented therefore remains explicitly unavailable.
 */
export function receiverSessionInspector(
  presentation: ReceiverPresentationSnapshot,
  progress: ReceiverProgressSnapshot | null,
): ReceiverSessionInspectorCopy {
  const active: ReceiverProgressSnapshot | null = matchingProgress(presentation, progress);
  return {
    phase: phaseCopy(presentation.phase),
    autoAction: actionCopy(presentation.autoAction),
    evidence: active === null ? '等待接收端证据' : '实时接收端证据',
    bottleneck: active === null ? '尚未形成可归因的接收链路' : bottleneckCopy(active),
    receiverComplete: countCopy(active, 0),
    decoderSubmitted: countCopy(active, 1),
    decoderOutput: countCopy(active, 2),
    renderCalled: countCopy(active, 3),
    presented: '未提供 · 待系统证据',
  };
}

function matchingProgress(presentation: ReceiverPresentationSnapshot,
                          progress: ReceiverProgressSnapshot | null): ReceiverProgressSnapshot | null {
  if (progress === null || presentation.generation <= 0 ||
      progress.sessionGeneration !== presentation.generation) {
    return null;
  }
  return progress;
}

function countCopy(progress: ReceiverProgressSnapshot | null, index: number): string {
  if (progress === null || index < 0 || index >= progress.stageCounts.length) { return '—'; }
  const value: number = progress.stageCounts[index];
  return Number.isFinite(value) && value >= 0 ? Math.floor(value).toString() : '—';
}

function phaseCopy(phase: ReceiverPhase): string {
  switch (phase) {
    case ReceiverPhase.Listening: return '等待设备';
    case ReceiverPhase.Authenticating: return '身份验证中';
    case ReceiverPhase.AwaitingApproval: return '等待本机允许';
    case ReceiverPhase.PreparingMedia: return '准备媒体链路';
    case ReceiverPhase.AwaitingAnchor: return '等待可靠锚点';
    case ReceiverPhase.Streaming: return '投屏中';
    case ReceiverPhase.Recovering: return '自动恢复中';
    case ReceiverPhase.Degraded: return '降级运行';
    case ReceiverPhase.Failed: return '接收失败';
    default: return '未连接';
  }
}

function actionCopy(action: PresentationAutoAction): string {
  switch (action) {
    case PresentationAutoAction.RebindWirelessListener: return '自动重新绑定无线监听';
    case PresentationAutoAction.RetryListener: return '按退避策略自动重试监听';
    case PresentationAutoAction.RequestAnchor: return '自动请求可靠锚点';
    case PresentationAutoAction.RebuildDecoderAndRequestAnchor: return '自动重建解码器并请求可靠锚点';
    case PresentationAutoAction.FallBackToReliableTransport: return '自动回退可靠传输';
    case PresentationAutoAction.ResumeListening: return '自动恢复设备监听';
    default: return '当前无自动恢复动作';
  }
}

function bottleneckCopy(progress: ReceiverProgressSnapshot): string {
  let label: string;
  switch (progress.bottleneckStage) {
    case ReceiverBottleneckStage.AwaitingAnchor:
      return '首个滞后：等待可靠锚点';
    case ReceiverBottleneckStage.DecoderSubmit:
      label = '解码提交';
      break;
    case ReceiverBottleneckStage.DecoderOutput:
      label = '解码输出';
      break;
    case ReceiverBottleneckStage.RenderCalled:
      label = '渲染调用';
      break;
    case ReceiverBottleneckStage.Presented:
      label = '呈现证据（系统暂未提供）';
      break;
    case ReceiverBottleneckStage.Fatal:
      return '首个异常：接收端致命错误';
    default:
      return '各已观测阶段正常推进';
  }
  return '首个滞后：' + label + ageCopy(progress.bottleneckAgeUs);
}

function ageCopy(ageUs: number): string {
  if (!Number.isFinite(ageUs) || ageUs <= 0) { return ''; }
  const millis: number = Math.round(ageUs / 100) / 10;
  return ' · ' + millis.toString() + ' ms';
}
