import { common, wantAgent } from '@kit.AbilityKit';
import { avSession } from '@kit.AVSessionKit';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { notificationManager } from '@kit.NotificationKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

interface TransferProgress {
  title: string;
  detail: string;
  fraction: number | null;
}

export class BackgroundKeeper {
  private readonly context: common.UIAbilityContext;
  private queue: Promise<void> = Promise.resolve();
  private task: backgroundTaskManager.ContinuousTaskNotification | null = null;
  private modes: string[] = [];
  private cancelledModes: string = '';
  private audioSessionActive: boolean = false;
  private transferActive: boolean = false;
  private mediaSession: avSession.AVSession | null = null;
  private foreground: boolean = true;
  private permissionRequested: boolean = false;
  private stopped: boolean = false;
  private progress: TransferProgress | null = null;
  private progressQueued: boolean = false;
  private lastProgressAt: number = 0;
  private progressTimer: number = -1;
  private readonly onCancel = (info: backgroundTaskManager.ContinuousTaskCancelInfo): void => {
    this.enqueue(async () => {
      if (!this.task || this.task.continuousTaskId !== info.id) return;
      this.cancelledModes = this.modes.join(',');
      this.task = null;
      this.modes = [];
      await this.reconcile();
    });
  };

  constructor(context: common.UIAbilityContext) {
    this.context = context;
    backgroundTaskManager.on('continuousTaskCancel', this.onCancel);
  }

  private enqueue(action: () => Promise<void>): void {
    this.queue = this.queue.then(action).catch((error: Error) => this.logFailure(error));
  }

  private logFailure(error: Error): void {
    hilog.warn(0x3200, 'UulanBackground', '%{public}s', error.message);
  }

  private async reconcile(): Promise<void> {
    const modes: string[] = [];
    if (!this.stopped && this.audioSessionActive) modes.push('audioPlayback');
    if (!this.stopped && this.transferActive) modes.push('dataTransfer');
    const key = modes.join(',');
    if (key !== this.cancelledModes) this.cancelledModes = '';
    if (modes.includes('audioPlayback')) {
      await this.startAudioSession().catch((error: Error) => this.logFailure(error));
    } else if (this.mediaSession) {
      const session = this.mediaSession;
      this.mediaSession = null;
      await session.destroy().catch((error: Error) => this.logFailure(error));
    }
    if (key === this.modes.join(',') || (key.length > 0 && key === this.cancelledModes)) return;

    if (modes.length === 0) {
      await backgroundTaskManager.stopBackgroundRunning(this.context);
      this.task = null;
    } else if (this.task) {
      const updated = await backgroundTaskManager.updateBackgroundRunning(this.context, modes);
      this.task = updated;
    } else {
      if (!this.foreground) return;
      const agent = await wantAgent.getWantAgent({
        wants: [{ bundleName: this.context.abilityInfo.bundleName, abilityName: this.context.abilityInfo.name }],
        operationType: wantAgent.OperationType.START_ABILITY,
        requestCode: 0,
        wantAgentFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
      });
      this.task = await backgroundTaskManager.startBackgroundRunning(this.context, modes, agent);
    }
    this.modes = modes;
    this.lastProgressAt = 0;
    await this.publishProgress();
  }

  private async startAudioSession(): Promise<void> {
    if (this.mediaSession) return;
    const session = await avSession.createAVSession(this.context, 'uulan-remote-audio', 'audio');
    this.mediaSession = session;
    try {
      await session.setAVMetadata({ assetId: 'uulan-remote', title: '远程桌面音频' });
      await session.setAVPlaybackState({ state: avSession.PlaybackState.PLAYBACK_STATE_PLAY });
      await session.activate();
    } catch (error) {
      this.mediaSession = null;
      await session.destroy();
      throw new Error((error as Error).message);
    }
  }

  setAudioSessionActive(active: boolean): void {
    if (this.stopped || this.audioSessionActive === active) return;
    this.audioSessionActive = active;
    this.enqueue(() => this.reconcile());
  }

  setTransferActive(active: boolean): void {
    if (this.stopped || this.transferActive === active) return;
    this.transferActive = active;
    if (active) {
      this.progressTimer = setInterval(() => this.scheduleProgress(), 60000);
    } else {
      clearInterval(this.progressTimer);
      this.progressTimer = -1;
      this.progress = null;
    }
    this.enqueue(() => this.reconcile());
  }

  setForeground(foreground: boolean): void {
    this.foreground = foreground;
    if (foreground && !this.stopped) {
      this.enqueue(() => this.reconcile());
      this.scheduleProgress();
    }
  }

  updateTransferProgress(title: string, detail: string, fraction: number | null): void {
    this.progress = { title, detail, fraction };
    this.scheduleProgress();
  }

  private scheduleProgress(): void {
    if (!this.transferActive || this.progressQueued || Date.now() - this.lastProgressAt < 1000) return;
    this.progressQueued = true;
    this.enqueue(async () => {
      this.progressQueued = false;
      await this.publishProgress();
    });
  }

  private async publishProgress(): Promise<void> {
    const progress = this.progress;
    const id = this.task?.notificationId ?? -1;
    if (!progress || id < 0 || !this.transferActive || !this.modes.includes('dataTransfer')) return;
    if (Date.now() - this.lastProgressAt < 1000) return;
    this.lastProgressAt = Date.now();
    if (!await notificationManager.isNotificationEnabled()) {
      if (this.foreground && !this.permissionRequested) {
        this.permissionRequested = true;
        notificationManager.requestEnableNotification(this.context).then(() => {
          this.lastProgressAt = 0;
          this.scheduleProgress();
        }).catch(() => {});
      }
      return;
    }
    if (!this.transferActive) return;
    await notificationManager.publish({
      id,
      notificationSlotType: notificationManager.SlotType.LIVE_VIEW,
      content: {
        notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_SYSTEM_LIVE_VIEW,
        systemLiveView: { typeCode: 8, title: progress.title, text: progress.detail }
      },
      template: {
        name: 'downloadTemplate',
        data: {
          title: progress.title, fileName: progress.detail,
          progressValue: Math.round(Math.max(0, Math.min(1, progress.fraction ?? 0)) * 100)
        }
      }
    });
  }

  stopAll(): void {
    if (this.stopped) return;
    this.stopped = true;
    clearInterval(this.progressTimer);
    this.progressTimer = -1;
    this.progress = null;
    this.enqueue(async () => {
      try {
        await this.reconcile();
      } finally {
        backgroundTaskManager.off('continuousTaskCancel', this.onCancel);
      }
    });
  }
}
