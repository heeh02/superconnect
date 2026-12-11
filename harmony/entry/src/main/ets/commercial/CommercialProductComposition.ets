import type { common } from '@kit.AbilityKit';
import { CommercialActivationController } from './CommercialActivationController';
import { HarmonyCommercialConfiguration } from './CommercialConfiguration';
import { HarmonyCommercialEmailActivationTransport } from './CommercialEmailActivationTransport';
import {
  AuthenticatedCommercialAccountSession,
} from './CommercialEmailActivation';
import { CommercialEmailSessionBinding } from './CommercialEmailSessionBinding';
import type { HarmonyCommercialAccountSession } from './CommercialStoreReferenceTransport';

/** Wires the checked raw-resource configuration to the formal Harmony commercial owner. */
export class HarmonyCommercialProductComposition {
  static configure(
    context: common.UIAbilityContext,
    controller: CommercialActivationController,
  ): boolean {
    let configuration: HarmonyCommercialConfiguration;
    try {
      configuration = HarmonyCommercialConfiguration.load(context);
      if (!configuration.productionReady()) { return false; }
      const codeEndpoint: string = configuration.endpoint('/v1/account/email/code');
      const sessionEndpoint: string = configuration.endpoint('/v1/account/email/session');
      controller.onAccountSession = (account: HarmonyCommercialAccountSession): void => {
        try {
          controller.configureCommercial(
            context,
            configuration.endpoint('/v1/store/verify'),
            configuration.endpoint('/v1/grants/refresh'),
            account,
            configuration.grantConfiguration(),
            configuration.endpoint('/v1/account/delete'),
          );
        } catch (error) {
          controller.cancelActivation();
        }
      };
      controller.configureEmailActivation(
        new HarmonyCommercialEmailActivationTransport(codeEndpoint, sessionEndpoint),
        (sessionToken: string, expiresAtUnixSeconds: number): HarmonyCommercialAccountSession | null => {
          try {
            const applicationUserName: string = CommercialEmailSessionBinding.applicationUserName(
              sessionToken, expiresAtUnixSeconds);
            return new AuthenticatedCommercialAccountSession(
              applicationUserName, sessionToken, expiresAtUnixSeconds);
          } catch (error) {
            return null;
          }
        },
      );
      return controller.activationAvailable();
    } catch (error) {
      controller.onAccountSession = null;
      return false;
    }
  }
}
