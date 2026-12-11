import { ReceiverExperienceCopyKeys as Copy } from './ReceiverDisplayModeContract.generated';
import { experienceText } from './ExperienceCopy';
import { Theme } from './Theme';

// WindowedView — the chrome shown over the small windowed preview: app title + status at the top, a
// "double-tap to go fullscreen" hint at the bottom, and a double-tap gesture covering the whole area
// (windowed mode is a passive preview — it doesn't forward input, so any double-tap means "fullscreen").
// The video XComponent itself is rendered (and sized) by the page behind this overlay.
@Component
export struct WindowedView {
  @Prop phaseText: string = '';
  @Prop headline: string = '';
  @Prop controlHint: string = '';
  @Prop previewWidth: number = 0;
  @Prop previewHeight: number = 0;
  @Prop compact: boolean = false;
  onEnterFullscreen: () => void = () => {};
  onOpenPanel: () => void = () => {};
  onBack: () => void = () => {};
  onStop: () => void = () => {};

  build() {
    Column() {
      Row() {
        Column({ space: 3 }) {
        Text('Superconnect')
            .fontSize(this.compact ? 16 : 20).fontWeight(FontWeight.Bold).fontColor(Theme.primaryTextDark)
          Text(this.phaseText + ' · ' + this.headline)
            .fontSize(Theme.small).fontColor(Theme.secondaryTextDark).maxLines(1)
        }.alignItems(HorizontalAlign.Start)
        Blank()
        Button(experienceText(Copy.devices)).height(Theme.controlMinHeight).onClick(() => { this.onBack(); })
      }.width('100%')

      Blank()

      Column({ space: 8 }) {
        Text(this.controlHint).fontSize(Theme.small).fontColor(Theme.secondaryTextDark)
          .maxLines(2).textAlign(TextAlign.Center)
        Row({ space: 10 }) {
          Button(experienceText(Copy.settings)).fontSize(Theme.small).fontColor(Theme.primaryTextDark)
            .backgroundColor(Theme.ballIdle).height(Theme.controlMinHeight).borderRadius(Theme.radius)
            .onClick(() => { this.onOpenPanel(); })
          Button(experienceText(Copy.fullscreen))
            .fontSize(Theme.bodyMobile).fontColor(Theme.primaryTextDark).backgroundColor(Theme.accent)
            .height(Theme.controlMinHeight).borderRadius(Theme.radius)
            .onClick(() => { this.onEnterFullscreen(); })
        }
        Button(experienceText(Copy.stop)).height(Theme.controlMinHeight).onClick(() => { this.onStop(); })
      }.alignItems(HorizontalAlign.Center)
      .padding({ left: 18, right: 18, top: 10, bottom: 10 })
    }
    .width(this.previewWidth).height(this.previewHeight)
    .justifyContent(FlexAlign.SpaceBetween)
    .padding(this.compact ? 14 : 22)
    .border({ width: 1, color: '#55FFFFFF' }).borderRadius(Theme.radius)
    .hitTestBehavior(HitTestMode.Block)
    .gesture(TapGesture({ count: 2 }).onAction((_e: GestureEvent): void => { this.onEnterFullscreen(); }))
  }
}
