import { ReceiverExperienceCopyKeys as Copy } from '../ui/ReceiverDisplayModeContract.generated';
import { experienceText } from '../ui/ExperienceCopy';
import {
  ControlOwnership,
  PresentationAutoAction,
  PresentationReason,
  ReceiverPhase,
} from './ReceiverPresentationTypes';
import type {
  ReceiverPresentationCopy,
  ReceiverPresentationSnapshot,
} from './ReceiverPresentationTypes';

/** Localized, effect-free copy projection. It never drives transport, decoder, input or recovery. */
export function receiverPresentationCopy(
  snapshot: ReceiverPresentationSnapshot,
): ReceiverPresentationCopy {
  let phase: string = '未连接';
  let headline: string = '准备开始协同投屏';
  let detail: string = '打开 Mac 端 Superconnect，选择这台平板。';
  let autoAction: string = '';
  switch (snapshot.phase) {
    case ReceiverPhase.Listening:
      phase = 'Listening'; headline = '等待设备连接';
      detail = snapshot.listenerReady
        ? '有线监听已就绪；启用无线后也可从同一局域网连接。'
        : '正在启动接收服务。';
      break;
    case ReceiverPhase.Authenticating:
      phase = 'Authenticating'; headline = '正在验证连接设备';
      detail = '正在核对设备身份与会话凭据。';
      break;
    case ReceiverPhase.AwaitingApproval:
      phase = 'Awaiting approval'; headline = '等待本机允许连接';
      detail = '请确认配对设备名称，只允许你认识的设备。';
      break;
    case ReceiverPhase.PreparingMedia:
      phase = 'Preparing media'; headline = '连接成功，正在准备画面';
      detail = '会话能力已确认，正在配置接收端媒体链路。';
      break;
    case ReceiverPhase.AwaitingAnchor:
      phase = 'Awaiting anchor'; headline = '正在等待首帧';
      detail = snapshot.videoWidth > 0
        ? `${snapshot.videoWidth}×${snapshot.videoHeight} · 解码器已就绪`
        : '解码器已就绪';
      autoAction = '已自动请求可靠关键帧';
      break;
    case ReceiverPhase.Streaming:
      phase = '正在投屏';
      headline = '正在投屏 · ' + experienceText(snapshot.control === ControlOwnership.Remote ? Copy.active : Copy.viewOnly);
      detail = '可进入全屏查看；返回设备页会保留当前会话。';
      break;
    case ReceiverPhase.Recovering:
      phase = 'Recovering'; headline = '正在自动恢复';
      detail = recoveryDetail(snapshot.reason);
      autoAction = actionCopy(snapshot.autoAction);
      break;
    case ReceiverPhase.Degraded:
      phase = 'Degraded'; headline = '连接仍可用，性能暂时受限';
      detail = recoveryDetail(snapshot.reason);
      autoAction = actionCopy(snapshot.autoAction);
      break;
    case ReceiverPhase.Failed:
      phase = 'Failed'; headline = '接收端暂时不可用';
      detail = failureDetail(snapshot.reason);
      autoAction = actionCopy(snapshot.autoAction);
      break;
    default:
      break;
  }
  const controlHint: string = snapshot.control === ControlOwnership.Remote
    ? '双指轻点为右键 · 在控制面板暂停输入可操作平板'
    : (snapshot.control === ControlOwnership.Local
      ? experienceText(Copy.paused) + ' · ' + experienceText(Copy.viewOnly)
      : (snapshot.control === ControlOwnership.Arming
        ? '正在把输入控制交给远端设备'
        : (snapshot.control === ControlOwnership.Releasing
          ? '正在安全释放远端输入控制'
          : experienceText(Copy.peerNotReady) + ' · ' + experienceText(Copy.viewOnly))));
  return {
    phase: phase,
    headline: headline,
    detail: detail,
    autoAction: autoAction,
    controlHint: controlHint,
    accessibility: headline + '。' + detail + (autoAction === '' ? '' : '。' + autoAction),
    notice: noticeCopy(snapshot.noticeReason),
    noticeAction: actionCopy(snapshot.noticeAction),
  };
}

function recoveryDetail(reason: PresentationReason): string {
  switch (reason) {
    case PresentationReason.DecoderFatal:
      return '视频解码器异常，保留最近可用画面。';
    case PresentationReason.DecoderBacklog:
      return '解码队列短暂拥塞，正在等待新关键帧。';
    case PresentationReason.DecoderInputFailure:
      return '解码输入暂时不可用，正在重新锚定画面。';
    case PresentationReason.UdpFallback:
      return '低延迟数据报链路不可用，画面将继续使用可靠传输。';
    case PresentationReason.WirelessEndpointChanged:
      return '无线网络已变化，发现服务需要重新绑定。';
    case PresentationReason.ListenerRetry:
      return '接收端口暂时不可用。';
    case PresentationReason.SoftwareVideoPath:
      return '当前使用兼容视频路径，画面仍可继续。';
    case PresentationReason.InputFailure:
      return '画面仍可继续，本机已收回输入控制。';
    default:
      return '链路正在重新建立稳定画面。';
  }
}

function failureDetail(reason: PresentationReason): string {
  if (reason === PresentationReason.DecoderRebuildFailed) {
    return '视频解码器自动重建失败，请断开后重新连接。';
  }
  if (reason === PresentationReason.ListenerBindFailed) {
    return '接收端口绑定失败，系统会按退避策略重试。';
  }
  if (reason === PresentationReason.SessionFailed) {
    return '设备验证或会话协商失败，接收端已安全关闭本次连接。';
  }
  return '接收链路已安全停止，请检查网络后重连。';
}

function actionCopy(action: PresentationAutoAction): string {
  switch (action) {
    case PresentationAutoAction.RebindWirelessListener:
      return '正在自动重新绑定无线监听与发现服务';
    case PresentationAutoAction.RetryListener:
      return '正在按退避策略自动重试监听';
    case PresentationAutoAction.RequestAnchor:
      return '已自动请求可靠关键帧';
    case PresentationAutoAction.RebuildDecoderAndRequestAnchor:
      return '正在自动重建解码器并请求可靠关键帧';
    case PresentationAutoAction.FallBackToReliableTransport:
      return '正在自动切换到可靠传输';
    case PresentationAutoAction.ResumeListening:
      return '接收端继续监听下一次连接';
    default:
      return '';
  }
}

function noticeCopy(reason: PresentationReason): string {
  if (reason === PresentationReason.WirelessEndpointChanged) { return '无线网络已变化'; }
  if (reason === PresentationReason.ListenerRetry) { return '无线接收端口暂时不可用'; }
  if (reason === PresentationReason.ListenerBindFailed) { return '接收监听异常'; }
  return '';
}
