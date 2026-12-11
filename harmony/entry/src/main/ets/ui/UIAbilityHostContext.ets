import type { common } from '@kit.AbilityKit';

/** Resolve a page's stage host without asserting that an absent or extension context is an Ability. */
export function uiAbilityHostContext(
  context: common.Context | undefined,
): common.UIAbilityContext | undefined {
  if (context === undefined) { return undefined; }
  const abilityContext: common.UIAbilityContext = context as common.UIAbilityContext;
  if (abilityContext.abilityInfo === undefined || abilityContext.abilityInfo.bundleName.length === 0) {
    return undefined;
  }
  return abilityContext;
}
