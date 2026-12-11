import { Theme } from '../ui/Theme';

/** Account-control section. Server completion, not this view, owns the deletion result. */
@Component
export struct CommercialAccountSettings {
  @Prop available: boolean = false;
  @Prop deleting: boolean = false;
  @State private confirming: boolean = false;
  onDeleteAccount?: () => void;

  build() {
    Column({ space: 8 }) {
      Text('账户设置').fontSize(13).fontWeight(FontWeight.Medium)
        .fontColor(Theme.accent).width('100%')
      Text('删除账号与授权数据').fontSize(15).fontColor(Theme.primaryText).width('100%')
      Text('删除会解除设备绑定并清除本机授权缓存；不会代替支付渠道处理退款。')
        .fontSize(12).fontColor(Theme.tertiaryText).width('100%')
      if (!this.confirming) {
        Button('删除账号与授权数据')
          .enabled(this.available && !this.deleting)
          .width('100%').height(40)
          .fontColor(Color.White).backgroundColor(Theme.busy)
          .onClick(() => { this.confirming = true; })
      } else {
        Column({ space: 8 }) {
          Text('确定删除？此操作会让本机回到未激活状态。')
            .fontSize(13).fontColor(Theme.busy).width('100%')
          Row({ space: 10 }) {
            Button('取消').layoutWeight(1).height(38)
              .onClick(() => { this.confirming = false; })
            Button('确认删除').layoutWeight(1).height(38)
              .fontColor(Color.White).backgroundColor(Theme.busy)
              .onClick(() => {
                this.confirming = false;
                this.onDeleteAccount?.();
              })
          }.width('100%')
        }.width('100%').padding(10).borderRadius(10).backgroundColor(Theme.canvas)
      }
      if (this.deleting) {
        Text('正在等待服务端完成删除…').fontSize(12).fontColor(Theme.busy).width('100%')
      }
      if (!this.available) {
        Text('账户删除服务尚未配置。').fontSize(12).fontColor(Theme.tertiaryText).width('100%')
      }
    }
    .width('100%').padding(12).borderRadius(Theme.radius)
    .backgroundColor(Theme.canvas).border({ width: 1, color: Theme.outline })
  }
}
