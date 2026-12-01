# 趣好推 helpuser.quhaotui.com 功能缺口审计

- 审计对象：`https://helpuser.quhaotui.com/`（根域名即入口，路由 `/` → `/home`）
- 审计方法：首页 HTML + `assets/app.*.js` + 全部 23 个懒加载 JS 分块静态分析（`~/workspace/quhaotui-ios/site/`），逐模块提取接口、字段、校验与文案；未登录、未调任何接口。
- 审计日期：2026-12-02
- 报告不含任何密钥、token、密码。

## 0. 结论速览

- 站是**趣好推用户端投放后台**，Vue 3 SPA（工程名 `fun-push`），标题「趣好推」，运营方**成都趣创数航科技有限公司**（用户协议，生效 2025-07-31）。
- 本质：广告投放平台——用户充值后创建投放任务，把自己的链接（支付宝碰一碰 `ur.alipay.com`、淘宝/天猫 `m.tb.cn`、生活号等）拿去买量，按点击（CPC）或按落地（CPA）计费；另有邀请返利、提现到支付宝。
- 路由 **18 个**，接口 **47 个**（axios 46 个 + 报表下载 1 个），全部同源（baseURL = 当前域名），无第三方业务接口。
- 登录后才能用；未登录进首页会先闪一下首页、随后因接口返回 -2000 跳登录页（与浏览器侧观察一致）。
- **纠正（2026-12-02，SPEC_DETAILS.md §0.1 代码核对）**：本审计多处写的「1=CPC / 2=CPA」是反的，代码是 **1=CPA、2=CPC**（首页 `put_type==1` 显示 CPA 单价、批量费用公式、费用文案多处一致）；批量模板对应关系也随之对调（CPA→64a6…xlsx，CPC 非 60→1c30…xlsx，CPC 60→ac68…xlsx）；首页数字 ≥1000 是 K 格式化（1500→1.5K），不是万级格式化；统计页「新密码与旧密码不能相同」是死代码（永不出现）。App 以 SPEC 为准。
- **注意一个出入**：浏览器侧曾看到另一种首页形态（签到/领现金/推广任务/复制链接的推广者首页），但**整套 JS 里没有任何“签到、领现金、推广任务”文案与相关接口**，只有投放者后台首页。推广者形态不在本包里，可能是另一套页面/另一域名/按账号切换的服务端下发，需另行确认——App 先按投放者后台做。
- 统计页是 **PC 端布局**（Element Plus 表格 + 200px 左侧菜单），手机上打开也是 PC 排版；原生 App 需要重排为移动端样式。
- 首页含 51.la 统计脚本（`sdk.51.la/js-sdk-pro.min.js`），属埋点，非业务功能，原生 App 不接。

## 1. 通信约定（app.js）

- axios 实例：`baseURL = window.location.origin`，超时 **5 秒**（`/PutTask/batchCreate` 单独 30 秒）。
- POST 默认 `Content-Type: application/x-www-form-urlencoded;charset=UTF-8`；GET 参数走 `params`。
- 鉴权：请求头 `token`，值取自 localStorage 的 `token`；无 token 时不带该头。
- 响应信封：`{code, msg, data}`；`code===200` 成功；`code===-2000` 登录失效 → 弹「登录失效，请重新登录」→ 清用户信息 → 跳 `/login`；其他非 200 弹 `msg`。
- 本地存的东西：`token`、邀请参数 `inviteId` / `ownerId`（未登录时从 `?inviteId=&owner_id=` 存下，登录/注册时带上）、广告弹窗日期 `AdtimeDay`（24 小时只弹一次）、代理登录记住的账号密码（AES 加密后存 localStorage；**原生 App 改用 Keychain，不复刻明文/AES 存法**）。
- 金额显示：余额、消耗类金额保留 3 位小数；提现预计到账按 1% 手续费算保留 2 位小数。
- 移动端判定：UA 含 android / iphone|ipad|ipod / windows phone / blackberry / opera mini；根字体按 375 宽换算（>768px 时系数 1，移动端最高 2 倍）。
- 首页组件 KeepAlive 缓存；`main` 除统计/代理登录页外挂 `pc-layout` 样式。

## 2. 接口总表（47 个）

### 2.1 登录 / 用户（app.js 模块 7149，11 个）

| 接口 | 方法 | 参数 | 用途 / 备注 |
|---|---|---|---|
| `/Login/login` | POST form | mobile, password 或 code, captcha_code, captcha_key, inviter?, owner_id? | 密码登录或短信验证码登录（二选一，互斥删除另一字段）；成功返回 `{token, new_user, is_agent, is_inviter}`；code 203 → 刷新图文验证码 |
| `/Agent/login` | POST form | mobile, password | 代理账号登录；成功同上（new_user → 绑定密码，is_agent → 统计） |
| `/User/getUserInfo` | GET | 无 | 用户信息：user_id, mobile, balance, total_expend, total_put, status, xht_customer_service（客服二维码图 URL）, xht_qq_service（加 QQ 群链接）；首页/各页挂载时调 |
| `/Login/sendSmsCode` | POST form | mobile, captcha_code, captcha_key, smsType:"register" | 发短信验证码（登录、注册、忘记密码三处共用，smsType 都是 "register"）；60 秒倒计时 |
| `/Login/register` | POST form | mobile, password, againPassword, code, captcha_code, captcha_key, inviter?, owner_id? | 注册；成功弹「注册成功」对话框 → 去登录 |
| `/Login/resetPwdSmsCode` | POST form | mobile, captcha_code, captcha_key, smsType:"register" | 忘记密码用的发码接口 |
| `/User/restPassword` | POST form | old_password, password, password_again | 修改密码（登录态）；成功后弹框 → 退出登录 → /login |
| `/User/bindPassword` | POST form | password, password_again | 免密/新用户首次设密码；可跳过 |
| `/Login/resetPwdByMobile` | POST form | mobile, password, password_again, code, captcha_code, captcha_key | 忘记密码提交 |
| `/Login/HelpUserpasswordFree` | GET query | key | 免密登录（路由守卫：任何页带 `?key=` 就先调它，成功后把 key 从地址里去掉再进页）；**代码里成功后没有往 localStorage 写 token，token 如何落地未确认**（可能靠服务端 Set-Cookie，需实测） |
| `/login/getCaptcha` | GET | 无 | 图文验证码：返回 `{image, key}`；点图刷新；登录/注册/忘记密码三处共用 |

### 2.2 投放任务 / 公共（模块 1552，21 个）

| 接口 | 方法 | 参数 | 用途 / 备注 |
|---|---|---|---|
| `GET /User/taskStatistics` | GET | 无 | 首页三数：today（今日投放数）、processes（投放中）、finish（已完成）；另有 `has_pause_task`（余额不足致暂停时为 1，首页弹余额不足提示） |
| `GET /PutTask/list` | GET | page, pageSize:10, record_start_time, record_end_time, list_order（投放速度：""全部/"0"均速/"-1"加速）, put_status（订单状态，服务端下发）, keywords（广告名称/ID/链接）, type（投放类型，服务端下发） | 首页投放历史列表；返回 `{totalCount, list[]}`；无限滚动 |
| `POST /PutTask/create` | POST form | 全部表单字段（见 3.4） | 新建投放；成功「添加成功」→ 清空表单 → 回首页 |
| `POST /PutTask/edit` | POST form | id + 全部表单字段 | 编辑投放；成功「保存成功」→ 返回 |
| `GET /Login/logout` | GET | 无 | 退出登录；成功后清 token → /login（首页设置抽屉、统计页都用它） |
| `GET /PutTask/inviteList` | GET | page, pageSize:10 | 邀请页好友列表 + `{total, withdrawable_rebate（可提取返利）, rebate_rebate（累计返利）}`；提现页也调它取可提返利 |
| `POST /PutTask/changeTaskStatus` | POST form | id, status:"0" | 取消投放；成功「取消成功」（首页、新增投放页都用） |
| `GET /Public/getList` | GET | 无（axios 配置直传） | 常见问题列表 `{list:[{id, title, content（HTML）}]}`；问题详情页直接用 store 里存的那条，无接口 |
| `GET /PutTask/getPutType` | GET | 无 | 投放类型字典：`[{type, name, across, billing_method（→put_type：1=CPC / 2=CPA）, cpc_put_money（默认单价）, cpc_put_num, cpc_auction（当前竞价值）, cpa_put_money:[{name, money, list_order}]（加速档位）, is_today_put（"1"可投当天/"2"否）, is_date（是否要投放时间范围）, default_deliver}]`；首页类型筛选与新增投放类型选择共用 |
| `POST /PutTask/pauseControl` | POST form | id, pause_status | 暂停投放（pause_status 0）/ 继续投放；余额 <3 时继续投放被拦，弹余额不足 |
| `POST /PutTask/getWaitRank` | POST form | id, type, action_money, put_time | 查排队量 → `{wait}`（前方等待 N 条链接）；首页优先抢量、新增投放都用 |
| `POST /PutTask/incrementLimit` | POST form | id, limit_num | 加量投放（改每日投放次数）；成功「修改成功」；输入框下限为原值 +1 |
| `POST /PutTask/getListStatus` | POST form | 无 | 订单状态字典：`[{label, value, bg_color, color}]`；首页状态筛选与卡片状态文案/颜色都取它（服务端下发，**状态码含义不在前端写死**；前端只硬编码了 put_status 11 显示「余额不足3元」、2 显示排队人数、3 显示「暂停投放」按钮、7 显示「暂停中」） |
| `POST /PutTask/speedUp` | POST form | id, list_order | 加速投放（切到更高价的 CPA 档位）；成功「加速成功」；无更高档位时弹「暂不支持加速」 |
| `POST /PutTask/auction` | POST form | id, action_money | 优先抢量（CPC 竞价加价）；成功「抢量成功」；校验见 3.3 |
| `GET /PutTask/checkMultiTask` | GET | 无 | 多任务检查：新建非 CPC（put_type!=1）投放前调；返回 `{multi, task_count}`，multi 时弹提示 |
| `POST /PutTask/batchCreate` | POST form | 全部 listDate 字段 + urlData(JSON 字符串） | 批量创建；返回 `{errorNum, successNum, successLine[]}`，部分成功时保留失败行并提示「N 条创建成功，M 条创建失败」 |
| `GET /public/helpAdLists` | GET | 无 | 首页广告弹窗列表 `{list:[{status, slots:[{pivot:{slot_id, ad_id}}], extra_data, url/path}]}`；status 0 的过滤掉；每天只弹一次 |
| `GET /Public/adClickLog` | GET | slotId, adId, userId | 点广告弹窗时记一次，再按广告的 url/path + extra_data（`a=b&c=d` 拆成 query）跳转 |
| `GET /PutTask/getLinkConsume` | GET | page, pageSize:20, id | 详情页按日消耗：`{totalCount, list:[{day_time, money, click_num}]}` |
| `GET /Public/getRegion` | GET | 无 | 地区字典（追加到内置的全国 + 北京/天津/上海/重庆之后） |

### 2.3 提现（模块 2516，6 个）

| 接口 | 方法 | 参数 | 用途 / 备注 |
|---|---|---|---|
| `POST /User/sendWithdrawSmsCode` | POST form | smsType:"withdraw" | 提现短信验证码；60 秒倒计时 |
| `POST /User/withdrawBalance` | POST form | money, mobile（支付宝账号）, name（实名）, code, type（"1"余额提现 / "2"返利提现） | 提现提交；成功弹服务端 msg |
| `GET /User/withdrawRebatesAccount` | GET | 无 | 提现账号列表 `[{id, rebate_account, name, is_default}]`；提现页自动取第一条填账号与实名 |
| `POST /User/addRebatesAccount` | POST form | name, rebate_account, is_default:1 | 新增提现账号 |
| `POST /User/editRebatesAccount` | POST form | name, rebate_account, is_default:1, id | 编辑提现账号 |
| `POST /User/delRebatesAccount` | POST form | id | 删除提现账号（先弹「确定删除吗？」警告） |

### 2.4 充值（模块 8107，5 个）

| 接口 | 方法 | 参数 | 用途 / 备注 |
|---|---|---|---|
| `GET /Recharge/getRechargeInfo` | GET | 无 | `{rechargeMoney:[{id, price}]（预设档位）, payType:[{id, title, image}]（支付方式）}`；服务端下发 |
| `POST /Recharge/createRecharge` | POST form | moneyId, payType（取 payType[0].id，无渠道选择 UI） | 预设档位充值 → 返回 `{payUrl}`，成功则整页跳 payUrl（站外 H5 支付） |
| `POST /Recharge/createCustomRecharge` | POST form | money, payType | 自定义金额充值 → 同上跳 payUrl |
| `GET /Recharge/consumeRecord` | GET | page, pageSize:20, startTime, endTime | 资金明细 `{totalCount, list:[{type, type_str, money, create_time, correlation_id, click_num, cpc_unit_price}]}`；type 12 时多显示 ID/投放量/投放均价 |
| `GET /Recharge/getPayStatus` | GET | id（query pay_id） | 支付成功页每 2 秒轮询；`status=="1"` 为支付成功，5 秒倒计时后回首页 |

### 2.5 代理 / 统计（模块 75 + window.open，4 个）

| 接口 | 方法 | 参数 | 用途 / 备注 |
|---|---|---|---|
| `GET /Agent/TopData` | GET | keyword, start, end | 数据总览顶部：create_count（创建广告数）、wait_count（等待投放）、put_count（投放中）、complete_count（已完成）、click_count（累计落地量）、flow_consume（累计消耗金额）+ ratio_create_count / ratio_complete_count / ratio_click_count / ratio_flow_consume（较上周期） |
| `GET /Agent/list` | GET | keyword, start, end, type, page, page_size | 统计表格 `{list:[{id, name, create_time, put_num, click_flow, consume_flow, put_status_str}], totalCount}`；type 切 tab 时 "consume" 会被改写成 "load" |
| `GET /Agent/listInfo` | GET | keyword, start, end, link_id | 某广告明细弹窗：`[{create_time（扣费时间）, click_num（落地量）, money（消耗金额）}]` |
| `GET /Agent/download` | GET（window.open 跳转下载） | keyword, start, end, type（自拼 URL 编码：%、+、空格、/、?、&、=、# 分别编成 %25/%2B/%20/%2F/%3F/%26/%3D/%23） | 下载报表（文件下载）；**不用 axios、不带 token 请求头，鉴权方式未确认** |

## 3. 逐页功能清单（18 个路由）

### 3.1 登录 `/login`
- 两档切换（底部「其它登录方式」切换）：密码登录（手机号 11 位 + 密码最长 20 位 + 图文验证码 6 位）/ 验证码登录（手机号 + 图文验证码 + 短信验证码 8 位，先取图文验证码再发短信，60 秒倒计时）。
- 必须勾选「我已阅读并同意《用户协议》」，否则弹「请阅读并勾选用户协议！」；协议是全屏弹窗，全文见附录（运营方、生效日、CPC 说明、不保证转化等）。
- 登录成功：token 存 localStorage；`new_user==1` → `/bindPassword`；`is_agent==1` → `/statistics`；`is_inviter` → 弹「邀请失败，只能邀请新用户」；带 `?goto=` 则跳 goto，否则回 `/`（即首页）。
- 入口：忘记密码 → `/forgetPassword`；新用户注册 → `/register`；图文验证码点图刷新，code 203 也刷新。

### 3.2 注册 `/register`
- 手机号 + 登录密码（20 位）+ 确认登录密码 + 图文验证码 + 短信验证码（smsType "register"，60 秒倒计时）+ 协议勾选；带 inviteId/ownerId 时一并提交。
- 注意：**前端不校验两次密码是否一致**（只校验非空），以后端为准；成功弹「注册成功」对话框 → 去登录。

### 3.3 首页 `/home`（核心页，接口 15 个）
- 顶部：账户余额（元，3 位小数）、提现 / 明细 / 充值三个入口；四个快捷入口：资金明细（→/record）、常见问题（→/problem）、邀请赚钱（→/invite）、联系客服（弹窗）。
- 三数卡片：今日投放数 / 投放中 / 已完成（`GET /User/taskStatistics`）。
- 投放历史列表（无限滚动，pageSize 10）：搜索框（广告名称、ID 或链接）+ 三组筛选：投放速度（全部/均速/加速 → list_order ""/"0"/"-1"）、订单状态（`getListStatus` 下发）、投放类型（`getPutType` 下发）；日期快捷筛 昨日/今日（record_start_time/record_end_time 为 YYYY-MM-DD）+ 日期区间选择器。
- 每条投放卡片字段：广告名、ID、投放日期、投放类型、投放速度、投放时间、状态文案+颜色（服务端字典）、排队时显示「(N 人)」、CPC 单价 / CPA 单价、优先抢量标识（cpc_auction>0）、今日点击、今日消耗、累计点击、累计消耗（万级格式化）、投放进度（today_click_num/day_limit_num，进度条）、投放点击（day_limit_num）。
- 卡片操作（按 put_status 与 type_status 组合显示）：编辑（→/Placement 带全部字段 query）、取消投放（changeTaskStatus status 0，二次确认）、再来一单（余额 <3 先弹余额不足；非 CPC 先调 checkMultiTask）、暂停投放 / 继续投放（pauseControl；余额 <3 时继续被拦）、加速投放（speedUp 选更高价档位，无则「暂不支持加速」）、加量投放（incrementLimit，下限原值+1）、优先抢量（auction，见 3.3 校验 + getWaitRank 查排队）。
- 点卡片统计区 → `/detail?name=&id=` 看按日消耗。
- 余额规则：`has_pause_task` 或余额 <3 时弹「小主，您的余额不足3元，广告已被系统暂停 / 充值后系统将自动为您继续投放！！」；新建/继续投放时余额 <3 直接弹余额不足去充值；投放进行中余额不足 3 元时状态置 11 显示「余额不足3元」。
- 广告弹窗：`GET /public/helpAdLists`，每天一次（AdtimeDay，24h），点广告先 `adClickLog` 再按 extra_data 跳转。
- 客服弹窗：客服二维码图（userInfo.xht_customer_service，长按保存）+ 说明（长按保存二维码或点下方加入 QQ 群；有疑问咨询群管理客服晴儿；客服在线时间工作日 9:00–18:00）+「加入QQ群」按钮（userInfo.xht_qq_service 链接）。
- 设置抽屉：提现账号（→/withdrawUser）、联系客服、修改密码（→/editPassword）、退出登录（logout → /login）。
- 首页带 `?inviteId=` / `?owner_id=` 时，未登录则存 localStorage；编辑返回后按 id 定位所在页重拉该页（editHandle 流程）。

### 3.4 新增投放 `/Placement`（接口 8 个）
- 表单字段：广告名（最长 10 字，仅对自己展示）、投放类型（`getPutType` 下发，默认 type "9"）、投放日期（默认当天，is_today_put=1 时；日期上限约 30 天）、投放日期区间（put_time 至 end_time）、投放时间范围（多段，默认 00:00:00–23:59:59；结束须晚于开始、段与段不可重叠；CPA 且 is_date=1 时必填）、投放地区（type "76" 时出现；默认全国 city_code "1"，内置直辖市北京 110000 / 天津 120000 / 上海 310000 / 重庆 500000，其余 `getRegion` 下发；全国与其他地区互斥多选）、投放链接 url、生活号主页分享链接 home_url（type 60/64 时）、CPC 单价（默认 cpc_put_money，可加价竞价）、投放速度档位（CPA 的 cpa_put_money 列表，显示「名 + 金额元」）、投放数量 limit_num（次/天）。
- 链接校验：type "10" 要求 `https://m.tb.cn/h.` 开头（淘宝/天猫店铺主页链接）；type "12" 要求 `https://ur.alipay.com/` 开头（支付宝碰一碰链接）；type 60 要求填 home_url。
- 三种模式共用一页（标题切换）：新增投放 / 编辑投放（query 带回全部字段；类型已下架时弹「该类型已下架」并转成再次投放）/ 再次投放（日期顺延到今天或明天；CPA 无时间范围且 is_date!=1 时默认全天 `[["000000","235959"]]`，无 end_time 时须先选结束时间）。
- 提交校验顺序：链接前缀 → CPA 时间范围/投放数量 → type 60 的 home_url → 名字；创建 `POST /PutTask/create`（「添加成功」→ 清空 → 回首页），编辑 `POST /PutTask/edit`（「保存成功」→ 返回）；页内也有取消投放（changeTaskStatus）。
- 批量创建（弹窗「批量新建」）：Excel/CSV 导入（SheetJS 解析；GB2312 乱码时自动按 GB2312 重读）；表头映射分三档——CPC：`投放链接`；CPA 非 60：`投放链接、投放数量(次/天)`；CPA type 60：`生活号主页分享链接、生活号作品分享链接、投放数量(次/天)`；也可逐条手动加；最多 30 条；费用预估 CPC 取档位价、CPA 取 cpc_money×数量；模板下载 3 个（cdn.yundps.com，2025/11/20）：CPC、 CPA 非 60、 CPA 60 各一；提交 `POST /PutTask/batchCreate`（`{...listDate, urlData}`），部分成功保留失败行。
- 文案规则：投放费用按具体落地量收费；投放中余额须大于 5 元否则暂停；广告费提前预扣，当天未投完顺延至第二天（另一处文案：投放金额自动退回账户余额，两处文案并存，以服务端为准）；升级投放速度只需补差价（切换档位时弹「需补 N 元差价，是否切换 X 投放？」）。

### 3.5 充值 `/recharge`（接口 3 个）
- 显示账户余额；预设档位（`getRechargeInfo.rechargeMoney`，服务端下发）+ 自定义金额（1–9999 元，最长 4 位）；支付方式列表展示（`payType`，服务端下发，图标+标题），但提交固定用第一个渠道，无渠道选择。
- 预设走 `createRecharge {moneyId, payType}`，自定义走 `createCustomRecharge {money, payType}`；成功返回 payUrl，整页跳去站外 H5 支付；payUrl 为空弹「支付失败，请重试」。
- 充值规则全文：1. 充值后金额只可用于广告投放；2. 账户欠费时充值后自动还清欠费；3. 未到账联系开放账号的运营处理；4. 禁止信用卡/花呗套现、资金非法流转，违者配合追责。

### 3.6 充值成功 `/paySuccess`（接口 1 个）
- 取 query `pay_id`，每 2 秒轮询 `GET /Recharge/getPayStatus {id}`；`status=="1"` 显示「充值成功」，5 秒倒计时后自动回首页；无 pay_id 弹「缺少支付参数」；失败弹「查询支付状态失败」/「网络错误，请稍后重试」。

### 3.7 明细 `/record`（接口 1 个）
- 顶部余额 + 充值入口；日期区间选择（可同日）；无限滚动，pageSize 20。
- 每条：类型文案 type_str、金额 ±￥（3 位小数，正负着色）；type 12 时多显示 ID（correlation_id）、时间、投放量（click_num）、投放均价（cpc_unit_price）；其余只显示时间；空态「暂无相关记录」。

### 3.8 提现 `/withdraw`（接口 4 个）
- 表单：提现金额、到账支付宝账号、支付宝账号实名、短信验证码（smsType "withdraw"，60 秒倒计时）；进页自动取默认提现账号填账号与实名；显示当前可用余额。
- 规则全文：单次最少 1 元最多 50 元，每天最多提现一次；前三次免费，之后每次收 1% 手续费；预计 5–10 分钟到账（高峰期可能延迟，1 个工作日内处理）；以官方转账形式直发支付宝，务必用可正常收款的账号。
- 预计到账实时算：金额 −1%（2 位小数），文案「提现金额以实际到账金额为准」。
- 提交：余额提现 type "1"、返利提现 type "2"（从邀请页带 `?type=fltx222` 进来时）；校验顺序：金额/账号/实名/验证码非空 → 提现后余额仍 ≥3 元直接提交；金额 > 余额弹「提现金额不能大于账户余额」；否则弹二次确认「提现后您的账户余额不足，广告费用广告将全部下架」。

### 3.9 邀请 `/invite`（接口 1 个）
- 可提取返利（元）+ 提取按钮（→ `/withdraw?type=fltx222`）、累计返利（元）；复制邀请链接（`{origin}/#/home?inviteId={user_id}`，剪贴板，iOS 用 textarea 兜底）；我的好友列表（无限滚动，pageSize 10）：手机号、已返利 ￥N 或「待消费」。
- 规则弹窗：复制链接发好友，好友通过链接注册即添加，一个用户只能被邀请成功一次；好友首次消费时得 1 元赏金；返利金额大于 1 元可提现到支付宝，每天最多提取一次。

### 3.10 忘记密码 `/forgetPassword`（接口 3 个）
- 手机号 + 新密码 + 确认新密码 + 图文验证码 + 短信验证码（`resetPwdSmsCode`，smsType "register"，60 秒倒计时）；提交 `resetPwdByMobile`；成功弹「密码重置成功」→ 去登录。

### 3.11 修改密码 `/editPassword`（接口 2 个）
- 当前密码 + 新密码 + 确认新密码（各 20 位）；提交 `restPassword`；成功弹提示 → 点「立即登录」→ 调 logout 清 token → /login；页内有「忘记密码？」入口。

### 3.12 绑定密码 `/bindPassword`（接口 1 个）
- 免密登录的新用户首次设密码：输入密码 + 确认密码 → `bindPassword` → toast 服务端 msg → 回 `/`；右上角「跳过」直接回 `/`。

### 3.13 常见问题 `/problem`（接口 1 个）
- `GET /Public/getList` 取全部问题列表（标题行）；点一条把整条存进 userInfo.problemItem → `/problemDetail`；支持 `?id=` 直接打开某条。

### 3.14 问题详情 `/problemDetail`（接口 0 个）
- 无接口：读 store 里的 problemItem，显示标题 + HTML 正文（服务端下发的 HTML，含 698px 定宽图片/表格，前端做了一串宽度替换适配移动端）。

### 3.15 提现账号 `/withdrawUser`（接口 4 个）
- 列表：支付宝账号 + 实名 +「默认」标识；新增 / 编辑（弹窗：支付宝账号、支付宝实名；保存时 is_default 恒为 1）/ 删除（先弹「确定删除吗？」警告）；空态「暂无数据」。

### 3.16 详情 `/detail`（接口 1 个）
- 路由 meta 标题写的是「提现账号」，实际是广告消耗详情：顶部广告名称 + ID；`GET /PutTask/getLinkConsume {page, pageSize:20, id}` 按日列表：时间（day_time）、金额 ￥、落地量（click_num）；无限滚动；空态「暂无相关记录」。

### 3.17 代理登录 `/AgentLogin`（接口 2 个）
- PC 端页面（Element Plus 表单）：账号 + 密码 + 记住密码；记住密码时密码 AES 加密存 localStorage（username 明文、password 密文），下次自动回填。
- 登录 `POST /Agent/login`；成功逻辑与普通登录相同（new_user → 绑定密码，is_agent → 统计）。

### 3.18 统计 `/statistics`（接口 4 个，PC 布局）
- 布局：左侧 200px 菜单（只有「数据总览」一项）+ 顶部栏（修改密码、退出）；是整站唯一的 PC 端页面。
- 筛选：广告名称关键词 + 开始/结束日期；顶部 6 数：创建广告数、等待投放、投放中、已完成、累计落地量、累计消耗金额，各带「较上周期」涨跌箭头（ratio_* 字段）。
- 表格（Element Plus，pageSize 10 可调）：ID、广告名称、创建时间、投放数量、落地量、消耗总额、广告状态、操作「明细」；明细弹窗：扣费时间、落地量、消耗金额（`listInfo`）。
- 下载报表：`GET {origin}/Agent/download?keyword=&start=&end=&type=` 新窗口打开下载（见 2.5 备注）。
- 顶部修改密码：原密码/新密码/确认（`restPassword`），新密码与旧密码相同弹「新密码与旧密码不能相同！」，成功弹「密码修改成功！」；退出调 logout → `/AgentLogin`。

## 4. 关键规则数字汇总

| 规则 | 数值 |
|---|---|
| 余额不足暂停线 | 余额 < 3 元：广告系统暂停、首页弹窗、新建与继续投放被拦；提现后余额 < 3 需二次确认 |
| 创建投放余额要求 | 文案要求余额大于 5 元，否则暂停投放 |
| 提现 | 单次 1–50 元；每天最多 1 次；前 3 次免费，之后 1% 手续费；5–10 分钟到账，高峰 1 工作日内 |
| 返利提现 | 返利 > 1 元可提；每天最多 1 次 |
| 邀请赏金 | 好友首次消费得 1 元；一人只能被邀请成功一次 |
| 充值 | 自定义 1–9999 元；预设档位服务端下发；只可用于投放；欠费自动抵扣 |
| 批量创建 | 最多 30 条 |
| 广告名 | 最长 10 字 |
| 验证码 | 短信 60 秒倒计时；图文验证码 6 位；短信验证码 8 位；手机号 11 位；密码最长 20 位 |
| 分页 | 首页/邀请/统计 10 条每页；明细/详情 20 条每页 |
| 请求超时 | 5 秒；batchCreate 30 秒 |
| 广告弹窗 | 每天 1 次（24 小时） |
| 客服 | 工作日 9:00–18:00；QQ 群；群管理客服晴儿 |
| 竞价加价 | 金额 > 0；不小于当前竞价值；小数位数不超过当前竞价的小数位 |
| 投放时间范围 | 默认 00:00:00–23:59:59；结束须晚于开始；多段不可重叠；CPA 默认全天为 [["000000","235959"]] |
| 投放日期 | 默认当天；选择上限约 30 天（代码 new Date + 30 天） |
| 支付成功 | 轮询 2 秒；成功后 5 秒回首页 |

## 5. 未确认项（需实测 / 浏览器侧确认，不编数）

1. 各接口在**未登录时**是否可调：除 `getCaptcha`（登录前必调，实为匿名）外，其余接口从代码看都走带 token 的 axios，服务端是否放行匿名未知；`getList`（常见问题）与 `helpAdLists`（广告弹窗）是否匿名可调需实测。
2. `GET /Login/HelpUserpasswordFree` 免密登录后 token 如何落地（代码里无 localStorage 写入），需实测响应体 / Set-Cookie。
3. 响应 data 的完整字段：只确认了渲染用到的字段；`getPutType` 单项、`getListStatus` 单项、`taskStatistics`、`getUserInfo.status` 等的其余字段需登录后实测。
4. put_status 各数值的中文含义：服务端字典下发，前端只硬编码了 11（余额不足 3 元）、2（排队）、3（投放中）、7（暂停中）；其余（1/4/6/8/9/10 等）以服务端字典为准。
5. 投放类型 type 代码（9/10/12/60/64/76 等）对应的名称与计费细节：名称由 `getPutType` 下发，前端只硬编码了链接前缀校验（10 → m.tb.cn，12 → ur.alipay.com）与地区（76）、生活号（60/64）分支。
6. `/Agent/download` 报表下载的鉴权与文件格式（新窗口打开、不带 token 头）。
7. 支付：payUrl 跳去哪个支付网关、回跳参数、pay_id 如何生成——需走一遍真实充值才知道；App 内跳外部支付页后如何回 App 待定。
8. 浏览器侧看到的推广者首页（签到/领现金/推广任务）不在本 JS 包里：可能另一套页面或按账号切换，需确认入口与接口后再补审计。
9. 「广告费提前预扣，当天未投完顺延至第二天」与「投放金额自动退回账户余额」两处文案并存，以服务端实际行为为准。

## 6. 原生 App 复刻最难的 3 个点

1. **批量创建的 Excel 导入**：网页内嵌了整个 SheetJS 库做 xlsx/csv 解析（含 GB2312 兜底），三档表头映射不同、最多 30 条、费用预估、部分成功保留失败行；原生需自己实现 xlsx 解析（或接轻量解析器）+ 三份 CDN 模板下载 + 批量表格编辑。
2. **充值支付闭环**：预设/自定义金额 → 服务端返回 payUrl → 整页跳站外 H5 支付 → 回跳 `/paySuccess?pay_id=` → 每 2 秒轮询确认；App 里要在应用内浏览器/Safari 与 App 之间接续支付回跳，且支付渠道由服务端下发、无固定渠道。
3. **统计页的 PC 表格重排**：Element Plus 大表格 + 分页 + 报表文件下载是桌面端做法；iPhone 上要重排成移动端卡片/表格，下载报表要落地到文件 App 或分享；另有免密登录 token 落地、图文验证码图片、客服 QQ 群二维码长按保存等细节要逐一对齐。

## 附录：用户协议要点（登录/注册弹窗，全文在 chunk 232）

- 运营方：成都趣创数航科技有限公司；官网 https://helpuser.quhaotui.com；生效日期 2025 年 7 月 31 日。
- 服务：广告投放管理、流量接入与变现、数据统计与分析、技术支持、客户服务。
- 注册须实名手机号；账号不得转让/出借；平台有权暂停或终止违规账户。
- 关键条款 4.5/4.6：平台任何投流选项均不保证任何助力，仅针对引流服务做优化，用户投什么链接自行筛选，与平台本身无关；点击按 CPC 计（一次点击即一次引流），平台只负责以广告形式引入用户所投链接的用户，**不保证任何转化效果**。
- 费用以平台公布规则为准；平台数据统计结果（展示量、点击量、消耗金额）是双方结算唯一依据。
- 争议解决：运营公司所在地有管辖权的人民法院诉讼。

## 7. 真机核对补充（用户手机浏览器实测，2026-12-02 03:42，以此为准）

- 首页已定是**投放者后台形态**（浏览器第一次见到的推广者首页不在本站包里，不做）。
- 登录：用户本人这次密码登录报“用户不存在或密码错误”，改短信验证码登录成功——App 里两种登录都要留。
- 注册多一个字段：邀请码（选填）。忘记密码、修改密码字段与审计一致。
- 首页：头像+手机号掩码、右上角设置、余额、提现>、明细、充值；快捷入口：资金明细、常见问题、邀请赚钱、联系客服；投放历史+新增投放；筛选：日期范围（默认当天，昨日/今日快捷）、搜索框（广告名/ID/链接）、投放速度、订单状态、投放类型三个下拉；历史每条：广告名、状态、ID、投放类型、投放日期、投放点击、CPC 单价、今日点击/今日消耗、累计点击/累计消耗、再来一单按钮。
- 常见问题 31 条（无搜索框，点条目进详情看正文，教程含图片）：淘宝通用、淘宝砍价、拼多多拉新、淘宝逛逛阅读人数、淘宝逛逛阅读次数、淘宝秒杀拉新、淘宝店铺关注、淘宝直播间引流、生活号浏览、生活号关注、美团酒店拉新、美团视频拉新、闪购天天红包盲盒、一淘砍价、支付宝碰一下、淘宝商品加购、淘宝商品收藏、淘宝拉新、快手商品收藏、京东拉新、京东商品收藏、支付宝碰一下生活号收藏、如何充值、如何提现、如何修改密码、如何邀请好友赚赏金、如何修改提现账号、如何查看资金明细、投放审核失败、无法提现、忘记密码。
- 新增投放类型 18 个（默认“碰一碰拉新 热门”）：碰一碰拉新 热门、淘宝商品加购、淘宝商品收藏、新淘宝商品收藏、淘宝砍价 限时低价、拼多多拉新 拼多多通用、淘宝逛逛阅读人数、淘宝逛逛阅读次数、淘宝秒杀拉新、淘宝店铺关注、生活号浏览 支付宝、生活号关注 支付宝、淘宝直播间引流、财富号阅读 支付宝、美团酒店拉新、美团视频拉新、闪购天天红包盲盒、一淘砍价；CPC 单价 0.0200 元+优先抢量；投放数量快捷 150/160/180+输入框，最小 50 次/天；广告名 0/10 仅自己可见；投放链接（https）+批量创建；提示：按落地量收费，余额须大于 5 元否则暂停投放。
- 充值：余额、充值金额选项、支付方式（微信/支付宝）、自定义金额、充值规则（充值不可提现、不可转让）、合计、充值按钮。
- 提现账号页：已绑默认支付宝账号，编辑/删除。设置下拉：提现账号、联系客服、修改密码、退出登录。客服弹窗：二维码（长按保存）、客服晴儿、在线时间工作日 9:00–18:00、加入 QQ 群按钮。
- 详情页累计详情实测为空（空态要处理好）。
- 实测异常（App 里要处理好，别照搬 bug）：图文验证码图片两次加载失败（要能点图重试+加载失败提示）；修改密码页一次请求超时（超时重试+友好提示）；充值页金额选项与支付方式区空白未渲染（服务端下发为空时显示空态/重试，不留白屏）。
