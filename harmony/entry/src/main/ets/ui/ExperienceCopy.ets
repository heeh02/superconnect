import type { resourceManager } from '@kit.LocalizationKit';
/** Native resource lookup for the shared semantic keys; keys are never display text. */
let resources: resourceManager.ResourceManager | null = null;
export function bindExperienceResources(value: resourceManager.ResourceManager): void { resources = value; }
export function experienceText(key: string): string {
  if (resources === null) { throw new Error('experience resources not bound'); }
  try { return resources.getStringByNameSync(key); }
  catch (error) { return '文本暂不可用 / Text unavailable'; }
}
