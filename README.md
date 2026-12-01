# 趣好推 Quhaotui

helpuser.quhaotui.com 的非官方第三方 iOS 客户端（SwiftUI，iOS 16.2+）。
投放后台全功能：登录/注册、首页投放历史与全部卡片操作、新增投放（含批量
创建与 xlsx/csv 导入）、充值（站外 H5 支付在 App 内 Safari 打开）、明细、
提现、提现账号、邀请、常见问题、投放详情、代理登录、统计。

## 版本

v1.0.0。App 内不写构建日期、构建号与 commit。

## 功能对照

- 审计报告：`GAP_AUDIT.md`（18 个路由、47 个接口）
- 接口细节 SPEC：`SPEC_DETAILS.md`（字段名、校验文案、三份批量模板 URL、
  与审计的出入纠正：put_type 代码是 1=CPA、2=CPC）

## 构建

GitHub Actions（`.github/workflows/build-unsigned-ipa.yml`，macos-26-intel，
XcodeGen + xcodebuild archive，未签名 IPA，供全能签等侧载安装）。

## 注意

- 登录与支付等关键流程只在真机验证后才算数；未验证的项见 GAP_AUDIT.md
  第 5 节与 SPEC_DETAILS.md 第 12 节。
- 推广者首页（签到/领现金/推广任务）不在本站 JS 包里，App 不做。
- 充值成功页：Safari 支付关闭后，先从 payUrl 的 query 里取 pay_id（取到就进
  PaySuccessView 每 2 秒轮询 getPayStatus，成功 5 秒回首页）；取不到不编假 id，
  改为刷新余额比对——余额涨了报“充值成功，当前余额￥X”，没涨提示去明细查看。
  pay_id 的生成方式站方 JS 未写明（SPEC §12.25），以真机实测为准。
