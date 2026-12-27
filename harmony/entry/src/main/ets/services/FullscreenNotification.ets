import { notificationManager } from '@kit.NotificationKit';
import { wantAgent, WantAgent, common, Want } from '@kit.AbilityKit';

const NOTIFICATION_ID: number = 4201;

// FullscreenNotification — a persistent "tap to exit fullscreen" notification. Its action re-foregrounds
// EntryAbility with scAction=exitFullscreen (handled in EntryAbility.onNewWant), giving the user a way
// out of immersive mode from the notification shade. Keeps notification/WantAgent logic out of the page.
export class FullscreenNotification {
  private static latest: number = 0;
  private static asked: boolean = false;
  private static pending: Promise<void> = Promise.resolve();

  static show(context: common.UIAbilityContext, onLog?: (msg: string) => void): void {
    const ticket: number = ++FullscreenNotification.latest;
    FullscreenNotification.pending = FullscreenNotification.pending.then(async (): Promise<void> => {
      if (ticket !== FullscreenNotification.latest) { return; }
      if (!FullscreenNotification.asked) {
        FullscreenNotification.asked = true;
        await notificationManager.requestEnableNotification(context);
      }
      if (ticket !== FullscreenNotification.latest) { return; }
      await FullscreenNotification.publish(context, ticket);
    }).catch((_error: Object): void => { onLog?.('fullscreen notification unavailable'); });
  }

  private static async publish(context: common.UIAbilityContext, ticket: number): Promise<void> {
    const target: Want = {
      bundleName: context.abilityInfo.bundleName,
      abilityName: 'EntryAbility',
      parameters: { 'scAction': 'exitFullscreen' } as Record<string, Object>,
    };
    const info: wantAgent.WantAgentInfo = {
      wants: [target],
      operationType: wantAgent.OperationType.START_ABILITY,
      requestCode: 0,
      wantAgentFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG],
    };
    const agent: WantAgent = await wantAgent.getWantAgent(info);
    if (ticket !== FullscreenNotification.latest) { return; }
    const request: notificationManager.NotificationRequest = {
      id: NOTIFICATION_ID,
      content: {
        notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
        normal: { title: 'Superconnect 投屏中', text: '点此退出全屏，返回小窗' },
      },
      wantAgent: agent,
    };
    await notificationManager.publish(request);
  }

  static cancel(onLog?: (msg: string) => void): void {
    FullscreenNotification.latest++;
    // A previously submitted publish can still complete after exit. Queue cancellation
    // behind it and before any subsequent fullscreen request.
    FullscreenNotification.pending = FullscreenNotification.pending.then(async (): Promise<void> => {
      await notificationManager.cancel(NOTIFICATION_ID);
    }).catch((_error: Object): void => { onLog?.('fullscreen notification already closed'); });
  }
}
