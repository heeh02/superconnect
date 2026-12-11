import { UIContext } from '@kit.ArkUI';
import { ReceiverExperienceCopyKeys as Copy } from './ReceiverDisplayModeContract.generated';
import { experienceText } from './ExperienceCopy';
import preferences from '@ohos.data.preferences';
import { bundleManager } from '@kit.AbilityKit';

export async function productVersion(): Promise<string> {
  try {
    const info = await bundleManager.getBundleInfoForSelf(bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
    return info.versionName + ' · 构建 ' + info.versionCode;
  } catch (error) { return '暂时无法读取版本'; }
}

export function markFullscreenHintsSeen(prefs: preferences.Preferences | null): void {
  if (prefs === null) { return; }
  try {
    prefs.putSync('seenFullscreenHints', true);
    prefs.flush().catch((): void => {});
  } catch (error) { /* A preference failure must not retain a dismissed overlay. */ }
}

/** Native confirmations for explicit destructive navigation, never ordinary Back. */
export function confirmRoleSwitch(context: UIContext, switchRole: () => void): void {
  context.showAlertDialog({ title: '切换投屏方向？',
    message: '将停止当前投屏并切换。返回设备主页不会停止当前会话。',
    primaryButton: { value: experienceText(Copy.cancel), action: (): void => {} },
    secondaryButton: { value: '停止并切换', action: switchRole } });
}

export function confirmAppExit(context: UIContext, exit: () => void): void {
  context.showAlertDialog({ title: '退出 Superconnect？', message: '退出会停止当前投屏。',
    primaryButton: { value: experienceText(Copy.cancel), action: (): void => {} },
    secondaryButton: { value: '停止并退出', action: exit } });
}
