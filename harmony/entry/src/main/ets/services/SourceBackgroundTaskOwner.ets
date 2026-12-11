import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { wantAgent, common } from '@kit.AbilityKit';
import type { Want, WantAgent } from '@kit.AbilityKit';

export type SourceBackgroundTaskCancelled = () => void;

/** Owns the OS-visible screen-recording continuous task for one Source session. */
export class SourceBackgroundTaskOwner {
  private readonly context: common.UIAbilityContext;
  private readonly onCancelled: SourceBackgroundTaskCancelled;
  private taskId: number | null = null;
  private active: boolean = false;
  private registered: boolean = false;
  private generation: number = 0;
  private pending: Promise<boolean> | null = null;

  constructor(context: common.UIAbilityContext, onCancelled: SourceBackgroundTaskCancelled) {
    this.context = context;
    this.onCancelled = onCancelled;
  }

  async start(): Promise<boolean> {
    if (this.active) { return true; }
    if (this.pending !== null) { return this.pending; }
    const generation: number = ++this.generation;
    const pending: Promise<boolean> = this.startForGeneration(generation);
    this.pending = pending;
    try { return await pending; }
    finally { if (this.pending === pending) { this.pending = null; } }
  }

  async stop(): Promise<void> {
    ++this.generation;
    const pending: Promise<boolean> | null = this.pending;
    const taskId: number | null = this.taskId;
    const wasActive: boolean = this.active;
    this.active = false;
    this.taskId = null;
    if (pending !== null) { await pending; }
    if (taskId !== null) {
      await this.stopTask(taskId);
    } else if (wasActive) {
      await this.stopTask(null);
    }
    this.unregisterCancellation();
  }

  private async startForGeneration(generation: number): Promise<boolean> {
    let started: boolean = false;
    try {
      if (!this.registerCancellation()) { return false; }
      const target: Want = {
        bundleName: this.context.abilityInfo.bundleName,
        abilityName: 'EntryAbility',
        parameters: { 'scAction': 'sourceBackground' } as Record<string, Object>,
      };
      const info: wantAgent.WantAgentInfo = {
        wants: [target],
        operationType: wantAgent.OperationType.START_ABILITY,
        requestCode: 0,
        wantAgentFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG],
      };
      const agent: WantAgent = await wantAgent.getWantAgent(info);
      if (generation !== this.generation) { return false; }
      const request: backgroundTaskManager.ContinuousTaskRequest =
        new backgroundTaskManager.ContinuousTaskRequest();
      request.backgroundTaskModes = [backgroundTaskManager.BackgroundTaskMode.MODE_AUDIO_RECORDING];
      request.wantAgent = agent;
      const notification: backgroundTaskManager.ContinuousTaskNotification =
        await backgroundTaskManager.startBackgroundRunning(this.context, request);
      if (generation !== this.generation) {
        await this.stopTask(notification.continuousTaskId ?? null);
        return false;
      }
      this.taskId = notification.continuousTaskId ?? null;
      this.active = true;
      started = true;
      return true;
    } catch (error) {
      this.active = false;
      this.taskId = null;
      return false;
    } finally {
      if (!started && this.taskId === null) { this.unregisterCancellation(); }
    }
  }

  private registerCancellation(): boolean {
    if (this.registered) { return true; }
    try {
      backgroundTaskManager.on('continuousTaskCancel', this.onContinuousTaskCancel);
      this.registered = true;
      return true;
    } catch (error) {
      return false;
    }
  }

  private unregisterCancellation(): void {
    if (!this.registered) { return; }
    try { backgroundTaskManager.off('continuousTaskCancel', this.onContinuousTaskCancel); }
    catch (error) { /* lease is already terminal */ }
    this.registered = false;
  }

  private async stopTask(taskId: number | null): Promise<void> {
    try {
      if (taskId !== null && taskId > 0) {
        await backgroundTaskManager.stopBackgroundRunning(this.context, taskId);
      } else {
        await backgroundTaskManager.stopBackgroundRunning(this.context);
      }
    } catch (error) {
      // Source teardown continues even when the OS has already released the lease.
    }
  }

  private readonly onContinuousTaskCancel =
    (info: backgroundTaskManager.ContinuousTaskCancelInfo): void => {
      if (!this.active || (this.taskId !== null && info.id !== this.taskId)) { return; }
      this.active = false;
      this.taskId = null;
      this.unregisterCancellation();
      this.onCancelled();
    };
}
