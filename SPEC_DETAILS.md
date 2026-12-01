# 趣好推原生 App 开发细节 SPEC

- 来源：`~/workspace/quhaotui-ios/site/` 全部 JS 静态分析（`app.js` + 23 个懒加载分块 + `index.html`），未联网、未登录、未调任何接口。
- 日期：2026-12-02。
- 写法：只写代码里能看到的事实；凡是代码没写、推不出来的，一律写「未确认」并写清原因，不猜。
-  chunk 与页面对照（路由定义在 `app.js` 模块 9325）：登录=107、注册=340、首页=381（共享 961/272/673）、充值=695、充值成功=882、明细=891、提现=356、新增投放=233（共享 272/673）、邀请=866、忘记密码=570、修改密码=141、绑定密码=335、常见问题=143、问题详情=280、提现账号=615、详情=988、代理登录=682、统计布局=985、统计数据=75、用户协议组件=232、共享 API 模块=961（模块 1552）、登录 API 模块=`app.js` 模块 7149、提现 API 模块=2516、充值 API 模块=8107。
- 通信约定（`app.js` 模块 5720）：axios，`baseURL = window.location.origin`，超时 5 秒（`/PutTask/batchCreate` 单独 30 秒）；POST 默认 `Content-Type: application/x-www-form-urlencoded;charset=UTF-8`；请求头 `token` 取自 localStorage 的 `token`，无 token 时不带；响应信封 `{code, msg, data}`，`code===200` 成功，`code===-2000` 弹「登录失效，请重新登录」→ 清用户信息 → 跳 `/login`，其他非 200 弹 `msg`；请求超时弹「请求超时，请刷新页面稍后重试」。localStorage 存：`token`、`inviteId`/`ownerId`（未登录时从 `?inviteId=`/`?owner_id=` 存下）、`AdtimeDay`（广告弹窗日期）、代理登录记住的账号密码（见 §11）。
- 金额显示：余额、消耗类金额保留 3 位小数（`toFixed(3)`）；提现预计到账按金额 −1% 保留 2 位小数。
- 首页数字 ≥1000 时格式化为 K：`e>=1000` 则 `(e/1000).toFixed(1)`，末尾 `.0` 去掉加 `K`（如 1500→`1.5K`，2000→`2K`），否则原样显示。
- `index.html` 的 viewport：`width=device-width,initial-scale=1,maximum-scale=1,minimum-scale=1,user-scalable=no`（禁止缩放）。
- 埋点：`index.html` 内嵌 51.la 统计脚本 `sdk.51.la/js-sdk-pro.min.js`，id 与 ck 均为 `KyBsWX8k2lhogQhj`；属埋点，非业务功能，原生 App 不接。

## 0. 与 GAP_AUDIT.md 的出入（以本次代码为准，审计有误处在此纠正）

### 0.1 put_type 映射：审计写反了，代码是 1=CPA、2=CPC

证据（多处一致）：

- 首页卡片渲染（chunk 381）：`1==e.put_type` 的分支显示「CPA单价：￥`cpa_money`」、投放速度取自 `cpa_put_money` 按 `list_order` 匹配的 `name`、进度条、加速投放按钮；另一分支显示「CPC单价：￥`cpc_money`」、投放点击 `day_limit_num`、优先抢量按钮。
- 新增投放页（chunk 233）：`1==m.put_type` 时从 `cpa_put_money` 生成速度档位列表；`2==m.put_type` 时才要求填 `limit_num`（投放数量）和投放时间范围（`is_date==1` 时）。
- 批量创建弹窗：`put_type==1` 时每条只有 `{url, list_order}`（速度档位），费用取档位价；`put_type==2` 时每条 `{url, limit_num}` 或 `{home_url, url, limit_num}`，费用取 `cpc_money × limit_num`。
- 费用说明：`2==m.put_type` 时底部文案是「投放费用按照具体落地量收费……」（CPC 按落地量收费）。

因此：`billing_method` → `put_type`，**1=CPA（按档位价/速度档位），2=CPC（按点击单价 × 次数）**。审计 §2.2、§3.3、§3.4 中「1=CPC / 2=CPA」的说法与代码相反，以本节为准；凡审计里按旧映射写的「CPC / CPA」定性都要按此对调理解。

### 0.2 模板 URL 与 put_type 的对应（同样按 0.1 对调）

模板下载代码（chunk 233 批量弹窗 `R` 函数，原样）：

```
"2"==l.listDate.put_type && 60==l.listDate.type ? open(ac68) :
"2"==l.listDate.put_type && 60!=l.listDate.type ? open(1c30) :
open(64a6)
```

即 **64a6 对应 put_type==1（CPA），1c30 对应 put_type==2 且 type≠60，ac68 对应 put_type==2 且 type==60**。审计把三份模板标为「CPC、CPA 非 60、CPA 60」是按错的映射标的，以本节为准。模板文件本身的实际表头未下载，见 §1「未确认」。

### 0.3 统计页「新密码与旧密码不能相同」是死代码

chunk 985 里错误提示框 `Z.value ? …"新密码与旧密码不能相同！"…` 的 `Z` 初始为 `false`，全文件没有任何一处给 `Z.value` 赋值（`Z.value=` 出现 0 次）。即前端没有新旧密码相同校验，该提示永远不会出现；是否由服务端拦截，未确认。审计 §3.18「新密码与旧密码相同弹……」的说法按代码不成立。

### 0.4 其他代码级出入（审计未写或写错）

- 邀请页首次加载用 `e.data.total`，后续翻页用 `e.data.totalCount`（chunk 866，两处不一致）；以哪个为准未确认，见 §6。
- 提现页实名校验是 bug：校验函数里第二、第三个判断都检查 `H.mobile`（`""===H.mobile` 出现两次，分别对应提示「请输入支付宝账号」「请输入支付宝账号实名」），`H.name` 为空不会被拦。见 §6。
- 编辑投放时类型已下架分支（chunk 233 `Pe`）：`m.type=j.value[K.value][0].type` —— `j.value[K.value]` 是对象，`[0]` 为 `undefined`，再取 `.type` 会抛 TypeError，「该类型已下架」toast 在这行之后，静态看执行不到；是否真机如此未实测。见 §2。
- 提现账号页「新增账号」按钮只在列表为空（`length<1`）时渲染；已有账号时页面上没有新增入口。见 §6。
- 提现账号列表每行都渲染「默认」标签，未按 `is_default` 判断。见 §6。
- 注册提交只校验手机号非空和协议勾选，不校验密码/确认密码/短信验证码非空，也不校验两次密码一致。见 §8。
- 忘记密码发短信验证码时只校验手机号非空，不校验图文验证码非空（与登录/注册不同）。见 §8。
- 登录验证码登录模式不校验图文验证码非空（只校验手机号、短信验证码、协议）；密码登录模式校验手机号、密码、图文验证码、协议。见 §8。
- 代理登录记住密码用 CryptoJS AES，口令硬编码在 JS 里：`w="mySecretKey123"`（chunk 682）。原生 App 改用 Keychain，不复刻该存法。
- `getUserInfo` 的 store 默认值里没有 `xht_qq_service` 和 `withdraw_num`，这两个字段是服务端返回后才有的；`withdraw_num`（已提现次数）在提现页用于判断是否收 1% 手续费（`>=3` 时显示手续费提示）。见 §6、§11。

## 1. 批量创建（chunk 233，`batch-creat-dialog` 组件 + 批量新建弹窗）

### 1.1 三份 CDN 模板完整 URL（已找到，条件按代码原样）

| 条件（代码原样） | 含义（按 §0.1 纠正后） | 完整 URL |
|---|---|---|
| `put_type=="2" && type==60` | CPC 且 type 60（生活号） | `https://cdn.yundps.com/file/2025/11/20/ac6828936f1e3011d33ca0229190519d.xlsx` |
| `put_type=="2" && type!=60` | CPC 且 type≠60 | `https://cdn.yundps.com/file/2025/11/20/1c300b802d2aba654cd0afc8ebd5be77.xlsx` |
| 其他（即 `put_type=="1"`） | CPA | `https://cdn.yundps.com/file/2025/11/20/64a6f6a6c5c671fd30aa2a2e2463c3c0.xlsx` |

下载方式：`window.open(url, "_blank")`。模板文件名本身未在代码里出现，只有 URL。

### 1.2 导入表头映射（代码期望的列名，原样）

- CPA（`put_type==1`）：`{url: "投放链接"}`；导入后每条的 `list_order` 强制设为当前 `listDate.list_order`（无 `list_order` 列）。
- CPC 且 type≠60（`put_type==2`）：`{url: "投放链接", limit_num: "投放数量(次/天)"}`。
- CPC 且 type==60（`put_type==2`）：`{home_url: "生活号主页分享链接", url: "生活号作品分享链接", limit_num: "投放数量(次/天)"}`。
- 解析：SheetJS（`XLSX.read({type:"binary", cellDates:true})`），只读第一个 sheet，`sheet_to_json`；接受 `.csv,.xls,.xlsx`（`accept` 属性），单文件（`limit:1`，`auto-upload:false`）；CSV 按文本读，xls/xlsx 按 ArrayBuffer 读；表头含 `�`（乱码）时自动按 `GB2312` 重读；空值/undefined/null 统一置为空字符串；超过 30 条时提示并只留前 30 条。

### 1.3 批量提交 `POST /PutTask/batchCreate`（表单 POST，超时 30 秒）

提交体：`{...listDate, urlData: JSON.stringify(条目数组)}`，即 §2 的 18 个 `listDate` 字段全部原样带上，再加 `urlData`（JSON 字符串）。

`urlData` 每条的字段（按模式，三种互斥，代码原样）：

- CPA（`put_type==1`）：`{url, list_order}`。
- CPC 且 type≠60：`{url, limit_num}`。
- CPC 且 type==60：`{url, home_url, limit_num}`（提交时对象字面量顺序是 `url, home_url, limit_num`；手动添加时是 `home_url, url, limit_num`，字段相同）。

返回：`{errorNum, successNum, successLine[]}`。`errorNum<=0` 时弹「添加成功」，清空列表并回首页（`replace("/")`）；部分成功时只保留失败行（`successLine` 是 1-based 行号，代码里 `map(e=>e-1)` 后过滤），弹 warning「`{successNum}条创建成功，{errorNum}条创建失败`」。`successLine` 之外的失败详情字段：未确认（代码只用这三个字段）。

### 1.4 费用预估（弹窗表格「费用」列与合计）

- CPA：取速度档位列表里 `value===行.list_order` 的 `money`，找不到为 0。
- CPC：`cpc_money × limit_num`，保留 2 位小数。
- 合计为各行费用之和。表格列：多选框、序号、`url` 列（`type==64` 时表头显示「生活号主页分享链接」，否则「投放链接」）、CPA 时「投放速度」列（下拉选档位）、CPC 时「投放数量(次/天)」列、费用列（`¥` + 金额）。

### 1.5 批量弹窗其他行为与文案（原文）

- 手动添加上限 30 条：「最多只能添加30条数据」。
- CPA 手动添加校验：「请先输入正确的链接和投放速度」（链接或速度为空）。
- CPC 手动添加校验：「请先输入正确的链接和投放量」（链接为空、数量为空或数量 <1；type 60 还要求 `home_url` 非空，共用同一句）。
- 提交空数据：「数据不能为空」。
- 导入超 30 条：「当前数据超过30条，仅处理前30条」。
- 文件类型不对：「格式错误，请删除后重新上传!」（含感叹号）。
- 删除选中：「确定要删除选中的 N 条数据吗？」（标题「提示」，`type:"warning"`）→ 成功「选中的数据已清除」→ 取消「已取消删除」；未选中时「请先选择要清除的数据」。
- 移除文件：「文件已删除」。
- 提交中遮罩文字：「上传中，请稍后...」。
- 弹窗标题「批量新建」，宽度 1200px；「一键清除」「下载模板」「上传模板」「新增」按钮。
- 「批量创建」入口按钮只在 PC 端显示（`ie.value` 为真，即非移动端 UA）且 `type!=108` 时显示；点击先走 §2.5 的 `Le` 校验（名字→投放日期→时间范围），通过后才打开弹窗，并把当前 `listDate` 与速度档位列表 `$.value` 传给弹窗。

## 2. 新增/编辑/再次投放（chunk 233，`PUT /PutTask/create`、`/PutTask/edit`）

### 2.1 表单对象 `listDate` 全部字段（18 个，初始值原样）

```js
{
  name: "",            // 广告名
  put_time: "",        // 投放日期，YYYY-MM-DD（CPC 时为区间开始日）
  url: "",             // 投放链接
  list_order: "0",     // CPA 速度档位值 / CPC 为 "0"
  type: "9",           // 投放类型代码，默认 "9"
  across: "1",         // 来自 getPutType 单项
  limit_num: "",       // 投放数量（次/天），CPC 用
  put_area_time: "",   // 展示用，"YYYY-MM-DD至YYYY-MM-DD"
  end_time: "",        // 投放结束日期，YYYY-MM-DD（CPC 区间）
  put_type: "",        // 计费类型，来自 billing_method：1=CPA、2=CPC
  time_list_all: [],   // 时间范围扁平数组，如 ["000000","235959", ...]
  time_list: [],       // 提交用，JSON 字符串，如 '[["000000","235959"]]'
  time_list_str: "",   // 展示用，如 "00:00:00 至 23:59:59；..."
  home_url: "",        // 生活号主页分享链接（type 60/64）
  action_money: "",    // 竞价金额（CPC 优先抢量）
  speed_money: "",     // 当前速度档位金额
  cpc_money: "",       // CPC 单价
  city_code: []        // 地区代码数组
}
```

注意：`put_area_time`、`time_list_str`、`time_list_all` 也是提交体的一部分（create/edit/batchCreate 都是 `{...m}` 全量提交），不是仅展示用。

### 2.2 `POST /PutTask/create` 与 `POST /PutTask/edit` 提交字段

- create：`{...listDate}`（上述 18 个字段全量）。
- edit：`{id, ...listDate}`，`id` 来自路由 query（编辑进入时 `v.value=e.id`）。
- 成功：create 弹「添加成功」→ 清空表单 → `replace("/")` 回首页；edit 弹「保存成功」→ 返回上一页。失败时无前端 toast（走响应拦截器的 `msg` 弹框）。
- 编辑进入的路由 query 字段（首页 `Na` 拼的）：`Time, url, name, order, type, id, status, time_list, start_time_area, end_time_area, limit_num, home_url, cpc_money, city_code`。其中 `Time`→`put_time`，`order`→`list_order`，`start_time_area`→`put_time`（区间开始）、`end_time_area`→`end_time`，`time_list` 是 JSON 字符串；`city_code`：type 76 且原值为空时传 `[1]`（全国），非 76 时传 `[]`，否则原值。
- 再次投放的路由 query 与编辑相同，另加 `orderType:"again"`；进入后日期顺延：原 `put_time` 当天 23:59:59 早于今天 23:59:59 则改为今天，否则 +1 天；`end_time` 有值时同样顺延；`put_area_time` 重算为 `put_time至end_time`；标题改为「再次投放」。
- 再次投放时 CPC（`2==m.put_type`）且 `is_date!=1` 且 `time_list` 为空时，提交前默认 `time_list='[["000000","235959"]]'`；此时若无 `end_time`，先弹「请选择投放日期结束时间」。
- 编辑时类型已下架：`Pe` 里 `j.value.findIndex(t=>t.type===e.type)==-1` 时走 `m.type=j.value[K.value][0].type`（见 §0.4，静态看会抛错）+ 弹「该类型已下架」+ 标题改为「再次投放」。

### 2.3 `GET /PutTask/getPutType` 返回项全部字段（代码用到的）

返回 `data` 本身就是数组（代码 `e.data.filter(...)`）。单项字段：

| 字段 | 用途（代码原样） |
|---|---|
| `type` | 类型代码（字符串，如 "9"/"10"/"12"/"60"/"64"/"76"/"108"） |
| `name` | 类型名，展示在类型选择器 |
| `across` | 决定底部费用文案分支：`"1"` 显示档位收费说明 + 顺延文案，否则显示退回文案；也存进 `listDate.across` |
| `billing_method` | → `listDate.put_type`：1=CPA、2=CPC |
| `cpc_put_money` | CPC 默认单价；也是竞价下限（「竞价金额不能小于…」） |
| `cpc_put_num` | CPC 最小投放次数 → `Q.value`，`limit_num` 输入框 `min` 与 placeholder「最小投放次数:N次/天」 |
| `cpc_auction` | 当前竞价值；`>0` 时显示「优先抢量」入口；小数位数决定竞价输入允许的小数位 |
| `cpa_put_money` | 数组，速度档位；单项字段 `name, money, list_order`；只取 `money>0` 的项生成档位列表 `{text: name+money+"元", value: list_order, money, name}` |
| `is_today_put` | `"1"` 可投当天（默认 `put_time` 当天，日期不可改）；`"2"` 不可投当天（清空日期等字段，日期可改） |
| `is_date` | 是否要投放时间范围：`"1"` 时 CPA 要求填时间范围；存进 `Z.value` |
| `default_deliver` | 字符串，逗号分隔的投放数量快捷选项，如切分后渲染为「投放数量(次/天)」的可点选项，点击即设 `limit_num` |
| `queue_num_notice` | 排队阈值：排队数 `wait` 与它比较，决定显示「等待时间较短」还是「等待时间长」 |
| `corner_mark` | 类型选项上的角标文字（如「热门」），有值时渲染在类型名右上角 |
| `title` | 类型说明标题，有值时显示在链接输入框右上角（蓝色小字），点击查常见问题 |
| `fun_push_id` | 与 `title` 配对：点击标题时调 `getList` 后按 `id==fun_push_id` 找问题并跳问题详情页 |

除以上字段外单项是否还有字段：未确认（代码只读这些）。

### 2.4 表单各区行为

- 广告名：`maxlength:"10"`，placeholder「仅对自己展示」。
- 投放类型：`getPutType` 列表单选；编辑模式下不可切换（`Ye` 里 `"编辑投放"!==A.value` 才允许）。
- CPC（`put_type==2`）区：投放日期区间（`put_area_time`，范围选择器，`allow-same-day`，`max-range:30`）、投放时间范围（仅 `is_date==1` 时出现，多段，默认 `00:00:00–23:59:59`）、投放地区（仅 `type==76` 时出现）、CPC 单价（`J.value` 档位，显示 `Number(value).toFixed(4)+"元"`）、优先抢量（非编辑模式且 `cpc_auction>0` 时出现）、投放数量（`default_deliver` 快捷选项 + 数字输入框，`min=cpc_put_num`）。
- CPA（`put_type==1`）区：投放日期（单个日期选择器，`min-date` 今天，`max-date` 今天+30 天）、投放速度（`$.value` 档位，显示 `name+money+"元"`）。
- 投放地区：默认 `[{city_code:"1", name:"全国"}]`；内置直辖市北京 110000、天津 120000、上海 310000、重庆 500000，其余由 `GET /Public/getRegion` 下发后追加（返回 `data` 为数组，单项字段 `city_code, name`；除此两字段外未确认）；全国与其他地区互斥多选（选全国清空其他，选其他去掉全国）；不选提交时弹「请选择地区」（注：`pe` 校验只在地区弹窗确认时触发，即 `le.value.length==0` 时弹该句；提交 `Qe` 里没有地区校验）。
- 生活号主页分享链接：`type==60` 与 `type==64` 时都出现该输入框（标题同为「生活号主页分享链接」）；但提交校验只要求 `type==60` 时 `home_url` 非空（见 §2.5）。
- 投放链接输入框：`type==60` 时 label/placeholder 为「生活号作品分享链接」；`type==108` 时为「淘宝/天猫店铺主页链接」；其他为「投放链接」/「请输入https链接」。编辑且原任务状态 `status` 为 9/10/7 时输入框禁用。
- 底部费用说明：CPC（`put_type==2`）：「投放费用按照具体落地量收费，投放过程中的广告需要确保账户余额大于5元，否则会暂停投放」；CPA 且 `across=="1"`：「1. {档位名}投放收费{金额}元，……。 若您投放广告后再升级投放速度，只需支付差价金额。」+「2.广告费提前预扣，若当天未投放完成， 顺延至第二天。」；CPA 且 `across!="1"`：「广告费提前预扣，若当天未投放完成， 投放金额自动退回账户余额。」（`across` 本身语义未确认，只确认它决定文案分支。）
- 取消投放按钮：编辑进入且原任务状态 `H.value` 为 1 或 2 时显示，调 `changeTaskStatus {id, status:"0"}`，成功「取消成功」→ 返回。
- 提交按钮高亮条件（仅样式，`submit-active`/`submit-none`，点击仍走 `Qe` 校验）：CPC：`name && put_time && url && (is_date==1 && time_list_str || is_date!=1) && limit_num && (type==60 && home_url || type!=60)`；CPA：`name && put_time && url && (type==60 && home_url || type!=60)`。

### 2.5 提交校验顺序与文案（`Qe`，原文，顺序即代码顺序）

1. `type=="10"` 且 `url` 不含 `https://m.tb.cn/h.` →「请输入https://m.tb.cn/h.开头的链接」
2. `type=="12"` 且 `url` 不含 `https://ur.alipay.com/` →「请输入https://ur.alipay.com/开头的链接」
3. CPC（`put_type==2`）：`time_list_str` 为空且 `is_date==1` →「请选择投放时间范围」；`limit_num` 为空 →「请选择投放数量」
4. `type==60` 且 `home_url` 为空 →「请输入生活号主页分享链接」
5. `name` 为空 →「请输入名字」

「批量创建」按钮的前置校验（`Le`，顺序）：`name` 为空 →「请输入名字」；`put_time` 为空 →「请输入投放日期」；CPA（`put_type==1`）且无 `time_list_str` 且 `is_date==1` →「请选择投放时间范围」；通过后把 `cpc_money` 置为 `action_money` 或 `J.value[0].value` 再打开批量弹窗。

### 2.6 时间范围与竞价校验文案（原文）

- 时间段添加：开始/结束默认 `00:00:00`/`23:59:59`；结束 ≤ 开始 →「结束时间必须晚于开始时间」；与已有段重叠（开始落在段内、结束落在段内、或包住整段）→「时间范围不能重叠」；成功 →「已添加时间范围」；确认时无段 →「请至少选择一个时间范围」。
- 时间范围确认后：`time_list_str` 用 `；` 连接各段，如 `00:00:00 至 23:59:59`；`time_list` 为 JSON 字符串，形如 `[["000000","235959"]]`（`HHMMSS`，去冒号）；`time_list_all` 为扁平数组。
- 竞价确认（`Te`）：`action_money<=0` →「竞价金额不能小于等于0」；小于 `cpc_put_money` →「竞价金额不能小于{cpc_put_money}」（数字原样插值）；小数位超过 `cpc_auction` 的小数位 →「小数点后最多只能输入{n}位」；三项任一失败都把 `action_money` 重置为 `J.value[0].value`。
- 排队量查询 `POST /PutTask/getWaitRank`：新增投放页参数 `{type, action_money, put_time}`，有 `id` 时带上 `id`；首页优先抢量参数 `{id, type, action_money, put_time}`；返回 `{wait}`。新增投放页内联显示（`put_time` 非空且 `cpc_auction>0` 且非编辑模式）：`wait==0` →「 前方暂无排队链接,可马上投放 」；`wait-queue_num_notice>0` →「 前方还有 {wait} 条链接，等待时间长，加价可加快投放 」；`wait-queue_num_notice<=0` →「 前方等待 {wait} 条链接,等待时间较短 」。无 `put_time` 时点「优先抢量」弹「请先选投放日期」。
- 优先抢量弹窗（首页与新增投放页共用组件，文案见 §9.3；三档文字与上面内联版略有不同，以 §9.3 为准）。

### 2.7 `GET /Public/getRegion`

无参数（调用时传了 `params` 但实际是空对象）。返回 `data` 为数组，单项用到 `city_code, name`。除此两字段外未确认。

## 3. 首页投放历史（chunk 381 + 共享 API 模块 961）

### 3.1 `GET /PutTask/list` 请求参数与返回

请求：`{page, pageSize:10, record_start_time, record_end_time, list_order, put_status, keywords, type}`。其中 `record_start_time/record_end_time` 为 `YYYY-MM-DD`；`list_order` 投放速度：`""` 全部、`"0"` 均速、`"-1"` 加速；`keywords` 为广告名称/ID/链接；`put_status`、`type` 取值由服务端字典下发。返回 `{totalCount, list[]}`；无限滚动，每页 10 条，滚动到底部 100px 内触发下一页；无更多时显示「没有更多了」。

`list[]` 每项在代码里读到的全部字段（按渲染/逻辑出现顺序）：

| 字段 | 用途 |
|---|---|
| `id` | 广告 ID；编辑/取消/详情等操作的 key |
| `name` | 广告名 |
| `put_status` | 订单状态码（服务端字典；前端硬编码见 §3.3） |
| `put_type` | 计费类型：1=CPA、2=CPC（见 §0.1） |
| `type` | 投放类型代码 |
| `type_status` | 类型是否在架：`1` 在架，其他值时显示「(已下架)」后缀且禁用编辑/再来一单/暂停等操作 |
| `record_time` | CPA 分支显示的投放日期 |
| `put_time` | CPC 分支显示的投放开始日期；也是 `getWaitRank` 参数 |
| `end_time` | CPC 分支显示的投放结束日期 |
| `time_list` | 数组，如 `[["000000","235959"]]`；CPC 分支显示第一段 `HH:MM:SS 至 HH:MM:SS`，多段时显示「更多」点开弹窗看全部 |
| `list_order` | CPA 速度档位值；与 `cpa_put_money` 匹配取档位名 |
| `cpa_put_money` | 数组，单项 `name, money, list_order`（与 §2.3 同形）；用于显示投放速度名和加速候选项 |
| `cpa_money` | CPA 单价（显示「CPA单价：￥」）；加速补差价计算用 `新档位 money - cpa_money` |
| `cpc_money` | CPC 单价（显示「CPC单价：￥」）；优先抢量默认单价 |
| `cpc_put_money` | CPC 原价；有竞价时以删除线显示 `￥{Number(cpc_put_money).toFixed(3)}` |
| `cpc_auction` | 竞价值；`>0` 且状态 1/2/3 且 `type_status==1` 时显示「优先抢量」按钮 |
| `cpc_auction_num` | `>0` 且 `put_status` 不为 6/9 时卡片右上角显示「优先抢量中」绿标 |
| `day_limit_num` | 投放点击（次/天）；CPC 进度分母；加量投放输入框的原值与下限 |
| `today_click_num` | 今日点击；CPC 进度分子；`>0` 时显示「投放进度：N%」 |
| `today_money` | 今日消耗（3 位小数） |
| `total_click` | 累计点击；`>0` 时才渲染今日/累计统计区 |
| `total_money` | 累计消耗（3 位小数） |
| `progress` | CPA 分支进度条百分比（0–1 之间的小数，渲染时 ×100，整数不留小数位，否则 2 位小数） |
| `wait_count` | 排队人数；`put_status==2` 且不为 `"--"` 且不为 0 时状态后显示「(N人)」 |
| `queue_num_notice` | 排队阈值（首页优先抢量弹窗里与 `wait` 比较） |
| `put_name` | 投放类型名 |
| `home_url` | 生活号主页链接（编辑/再来一单回填） |
| `url` | 投放链接（编辑/再来一单回填） |
| `city_code` | 地区代码数组（编辑/再来一单回填；type 76 且为空时回填 `[1]`，非 76 回填 `[]`） |
| `show_speed_up` | `put_status` 为 1/2 时与之共同决定是否显示「加速投放」按钮 |
| `status` | 编辑回填用（`De.value=e.status`，控制链接输入框禁用与取消投放按钮显示） |

除以上字段外单项是否还有字段：未确认（代码只读这些）。`put_status` 各数值的中文含义：未确认（服务端字典下发，前端只硬编码了 11、2、3、7 的显示，见 §3.3）。

### 3.2 `POST /PutTask/getListStatus` 订单状态字典

请求体：首页调用时无参数。返回 `data` 为数组，单项字段：`label, value, bg_color, color`。首页在前面加一项 `{text:"全部", value:""}` 做筛选器；卡片上 `stateStr=label`、`stateColor=color`、`bgColor=bg_color`（按 `put_status===value` 匹配；匹配不到时代码会抛错，见 §12）。除这四个字段外单项是否还有字段：未确认。

### 3.3 `GET /User/taskStatistics` 首页三数

请求无参数。返回 `data` 读到的字段：`today`（今日投放数）、`processes`（投放中）、`finish`（已完成）、`has_pause_task`（余额不足致暂停时为 1）。除这四个字段外是否还有：未确认。`has_pause_task==1` 时首页弹余额不足弹窗（文案见 §9.2）。

### 3.4 首页卡片操作（按 `put_status` 与 `type_status` 组合显示，代码原样）

- 编辑（→ `/Placement` 带 §2.2 的 query）：CPA 分支要求 `put_status` 在 1/2/9/10/11 且 `type_status==1`；CPC 分支要求 `put_status` 在 1/2/9/10/7/11 且 `type_status==1`。
- 取消投放：`put_status` 为 1/2/9/11（CPA）或 1/2/7/9/11（CPC）；先弹确认「确认要取消投放吗？」（关闭/确定），调 `POST /PutTask/changeTaskStatus {id, status:"0"}`，成功「取消成功」。
- 再来一单：`put_status` 为 8/4/6/10 且 `type_status==1`；余额 <3 先弹余额不足弹窗（`Xa`）；CPC（`put_type!=1`）先调 `GET /PutTask/checkMultiTask`，返回 `{multi, task_count}`，`multi` 为真时弹「您还有{task_count}条广告未投放哦」弹窗（见 §9.2），否则进 `/Placement?orderType=again`。`checkMultiTask` 返回除 `multi/task_count` 外是否还有字段：未确认。
- 暂停投放：`put_status==3` 且 `type_status==1`，调 `POST /PutTask/pauseControl {id, pause_status:0}`。
- 继续投放：`put_status` 为 7 或 11 且 `type_status==1`，调 `POST /PutTask/pauseControl {id, pause_status:1}`；余额 <3 且 `put_status==11` 时先弹余额不足弹窗，不调接口。
- 加速投放（CPA，`put_status` 为 1/2 且 `show_speed_up` 为真）：候选项取本条 `cpa_put_money` 里 `money > cpa_money` 且 `list_order < 当前 list_order` 的项；无候选弹「暂不支持加速」；有则底部选择器选档位，确认时弹「需补{新档位money - cpa_money}元差价，是否切换{新档位name}投放？」，确认调 `POST /PutTask/speedUp {id, list_order: 选中档位.list_order}`，成功「加速成功」。
- 加量投放（CPC，`put_status` 在 1/2/9/10/7/11 之外……代码条件是 `1!=put_status && 2!=put_status && 7!=put_status && 9!=put_status` 时不显示加量入口，即状态 1/2/7/9 时显示）：输入框 `min` 为原 `day_limit_num`，placeholder「最小不低于{原值+1}」，调 `POST /PutTask/incrementLimit {limit_num: 输入值, id}`，成功「修改成功」。
- 优先抢量（CPC，`put_status` 在 1/2/3 且 `type_status==1` 且 `cpc_auction>0`）：弹窗标题「优先抢量」，副标题「默认单价{cpc_money}/次点击,高于{cpc_money}可优先拿量」，输入框 placeholder「请输入加价金额」，「查看排队量」调 `getWaitRank`（空输入时弹「请输入」）；确认校验（与 §2.6 相同三句，`cpc_auction` 来自本条）：「竞价金额不能小于等于0」「竞价金额不能小于{cpc_auction}」「小数点后最多只能输入{n}位」（n 为 `cpc_auction` 的小数位数，整数时为 4）；调 `POST /PutTask/auction {id, action_money}`，成功「抢量成功」。
- 点卡片统计区 → `/detail?name={name}&id={id}`。
- 搜索框 placeholder：「请输入广告名称、ID或链接进行搜索」；日期快捷筛「昨日」「今日」；筛选器默认值文案：「投放速度」「订单状态」「投放类型」。

### 3.5 广告弹窗 `GET /public/helpAdLists`

无参数。返回 `data.list[]`，过滤掉 `status==0` 的项（`0!=e.status` 才保留）。单项读到的字段：`id`（轮播 key）、`image`（轮播图 `src`）、`status`、`slots`（数组，取 `[0].pivot.slot_id` 与 `[0].pivot.ad_id`）、`extra_data`（形如 `a=b&c=d` 的字符串）、`url`、`path`（跳转目标取 `url || path`）。除以上字段外单项是否还有字段：未确认；`slots` 除 `pivot.slot_id/ad_id` 外是否还有字段：未确认。

展示：首页挂载时调取；`localStorage.AdtimeDay` 存当天 0 点时间戳；已存且距今 <24 小时（86400000ms）则不弹，否则更新为当天 0 点并展示；全部广告以 3 秒自动轮播（`autoplay:3000`）展示。点击广告：先调 `GET /Public/adClickLog {slotId, adId, userId}`（`userId` 为当前 `userInfo.user_id`），`code==200` 后按 `extra_data` 拆成 query（`&` 分隔，`=` 分隔键值，数字值转 `Number`）跳内部路由 `{path: url||path, query}`。`adClickLog` 返回内容：未确认（代码只判断 `code==200`）。

## 4. 用户协议全文（chunk 232，组件名 `UserAgreement`）

协议在登录与注册页以全屏弹窗展示（组件 `UserAgreement`，chunk 232 模块 58）。以下为组件内全部文本，按原文顺序完整抄录（标题、正文、条款编号均与代码一致；其中 7.3 原文为「您同意平台根据服务需要处理该等数据。」）：

**趣好推投流平台用户服务协议**

生效日期：2025年7月31日

重要提示：在您（以下称为“用户”或“您”）注册、登录、使用本广告投流平台（以下简称“平台”或“本平台”）提供的服务之前，请务必仔细阅读、充分理解本《用户服务协议》（以下简称“本协议”）的全部条款，特别是以加粗形式标注的条款，这些条款可能涉及免除或限制平台责任、对用户权利的限制以及争议解决方式等重大事项。如您不同意本协议的任何内容，请立即停止访问或使用本平台。您的注册、登录、使用等行为即视为您已阅读并同意接受本协议的全部约束。

1. 定义与解释

1.1 平台：由成都趣创数航科技有限公司运营的趣好推平台（官网：https://helpuser.quhaotui.com），通过网站、客户端应用程序等形式向用户提供广告投放、流量管理、数据分析等服务的在线平台。

1.2 用户：指完成本平台注册程序，获得本平台账户，并接受本平台服务的个人、法人或其他组织。

1.3 服务：指平台向用户提供的包括但不限于广告投放管理、流量接入与变现、数据统计与分析、技术支持、客户服务等所有相关服务。

1.4 账户：指用户为使用平台服务而注册的唯一身份标识，用户需通过账户和密码（或其他平台认可的方式）登录平台。

1.5 用户内容：指用户在使用平台服务过程中上传、发布、传输或通过其他方式提供的任何内容，包括但不限于广告素材（图片、视频、文案等）、网站链接、应用程序、数据、个人信息等。

1.6 平台规则：指平台已经发布或将来可能发布的各类规则、规范、管理办法、实施细则、通知、公告等，均为本协议不可分割的组成部分，与本协议具有同等法律效力。

2. 协议的接受与变更

2.1 您确认，在您完成注册程序或以其他平台允许的方式实际使用平台服务时，您应当是具备完全民事权利能力和完全民事行为能力的自然人、法人或其他组织。若您不具备前述主体资格，则您及您的监护人应承担因此而导致的一切后果。

2.2 平台有权根据需要不时地修改本协议或任何适用于服务的平台规则。修改后的内容将通过平台网站、客户端或其它合理方式进行公告。该等修改自公告发布之日起生效。如果您不同意相关修改，您有权停止使用平台服务；如果您继续使用平台服务，则视为您已接受修改后的协议和规则。

3. 账户注册与管理

3.1 账户真实性：您注册时需提供实名手机号、确保实名手机号合法合规。平台有权对您提供的信息进行核实，若发现信息不实，平台有权暂停或终止您的账户，并拒绝您使用平台服务的部分或全部功能。

3.2 账户安全：您应对您的账户和密码的安全负全部责任。您不得将账户转让、出借、赠与或以其他任何形式交由他人使用。您同意，任何通过您的账户和密码进行的操作均视为您本人的行为，您应承担由此产生的一切法律后果。

3.3 账户异常：如发现任何未经授权的账户使用行为或其他安全漏洞，您应立即通知平台。平台将协助您采取措施，但平台对非因自身过错导致的损失不承担责任。

4. 服务内容与使用规范

4.1 服务提供：平台将按照本协议及相关平台规则向您提供服务。平台保留在任何时候自行决定对服务或其相关部分进行变更、升级、修改、暂停或终止的权利，且无需另行通知您。

4.2 合法使用：您承诺使用平台服务的一切行为均符合国家法律法规、监管规定及本协议和相关平台规则的要求，不利用平台服务从事任何违法违规活动，包括但不限于：
● 发布或推广虚假、欺诈、误导性广告；
● 发布或推广涉及赌博、色情、暴力、恐怖、毒品、侵犯他人知识产权或其他合法权益的内容；
● 发布或推广违反国家法律法规、政策或社会公序良俗的内容；
● 利用技术手段恶意点击、刷量、作弊，干扰平台正常运行或损害其他用户利益；
● 未经授权收集、使用或泄露他人个人信息；
● 其他平台有合理理由认为不适当的行为。

4.3 内容责任：您应对您提供的用户内容负全部责任。您保证您拥有用户内容的所有权或合法授权，且用户内容不侵犯任何第三方的合法权益（包括但不限于知识产权、肖像权、隐私权等）。平台有权对用户内容进行审核，但该审核不代表平台对用户内容的合法性、真实性、准确性承担任何责任。

4.4 平台权利：平台有权依据其独立判断，对涉嫌违反本协议或相关平台规则的用户内容采取删除、屏蔽、断开链接等措施，或对违规用户采取警告、限制功能、暂停服务、终止账户等处罚措施，而无需事先通知您。平台对此类措施不承担任何责任。

4.5 平台说明：平台任何投流选项均不保证任何助力，平台仅针对相关引流服务的优化，用户投放什么类型的链接，均由用户自行筛选后投放，与平台本身无关！

4.6 平台点击：平台的点击次数视为一个广告引流即cpc形式，平台只负责给用户通过广告的形式引入平台用户所投放的链接，平台不保证任何转化效果，需要用户自行分析并根据实际情况投放。

5. 费用与结算

5.1 费用标准：平台服务的收费标准、支付方式等以平台公布的规则。平台有权根据市场情况调整收费标准，调整后的标准将通过平台公告及常见问题板块等方式通知您。

5.2 结算依据：平台提供的数据统计结果（如展示量、点击量、消耗金额等）是双方结算的唯一依据。除非有明确证据证明平台数据统计存在重大错误，否则平台数据具有最终效力。

6. 知识产权

6.1 平台知识产权：平台服务中包含的任何文本、图片、图形、音频、视频、软件、代码、界面设计、版面框架、数据等所有内容，除用户内容外，其知识产权及相关权利均归平台或其权利人所有。未经平台或其权利人明确授权，您不得复制、修改、出租、出售、传播或创作衍生作品。

6.2 用户内容授权：您授予平台一项全球性、免许可费、非独占的许可，允许平台在为您提供服务所必需的范围内使用、复制、修改、改编、发布、翻译、分发、执行和展示您的用户内容。该许可期限为您用户内容在平台上存在期间。

6.3 反馈：您向平台提供的任何建议、意见或其他反馈，均视为您授予平台一项永久、不可撤销、全球范围内的、免许可费的、可再许可的权利，平台有权将该等反馈用于任何商业或非商业目的，而无需向您支付任何报酬。

7. 隐私与数据保护

7.1 隐私政策：平台将按照《隐私政策》的规定收集、使用、存储和保护您的个人信息。《隐私政策》构成本协议不可分割的一部分。

7.2 数据使用：平台有权在遵守法律法规和隐私政策的前提下，对服务过程中收集的数据（包括但不限于用户行为数据、广告效果数据等）进行去标识化处理，并用于优化服务、进行数据分析、模型训练、广告定向投放等商业目的。

7.3 第三方数据：您承诺，您向平台提供的任何数据（包括用户内容中包含的数据）均已获得合法授权，不侵犯任何第三方的隐私权或数据权利。您同意平台根据服务需要处理该等数据。

8. 免责与责任限制

8.1 “按现状”提供服务：平台服务以“按现状”和“可得到”的基础提供。平台不保证服务不会中断，也不保证服务的及时性、安全性、准确性或完整性。您理解并同意，使用平台服务的风险由您自行承担。

8.2 不可抗力：平台对因不可抗力（如自然灾害、战争、罢工、政府行为、网络攻击、病毒入侵、电信故障等）导致的任何服务中断、数据丢失或其他损失不承担责任。

8.3 第三方责任：平台可能包含指向第三方网站或资源的链接。平台不对该等第三方网站或资源的可用性、内容、产品或服务负责。您与第三方之间的任何交易或纠纷，由您与第三方自行解决。

9. 赔偿

9.1 用户赔偿义务：如因您违反本协议、相关平台规则或您的用户内容侵犯任何第三方的合法权益，导致平台或其关联公司、董事、员工、代理人遭受任何索赔、要求、损失、责任、成本或费用（包括合理的律师费），您应负责赔偿，并使平台及其关联方免受损害。

9.2 平台权利：平台有权自行承担费用，对任何由第三方提起的、声称您的用户内容侵犯其权利或您违反本协议的主张进行抗辩；您同意在平台提出要求时，向平台提供必要的协助。

10. 协议的终止

10.1 终止权利：您有权随时通过注销账户的方式终止本协议。平台有权基于其独立判断，在认为您违反本协议或相关平台规则时，暂停或终止您的账户及服务，而无需承担任何责任。

10.2 终止后果：协议终止后，您使用平台服务的权利立即终止。平台有权删除您的账户信息和相关数据，但法律法规另有规定的除外。本协议中依其性质应继续有效的条款（如知识产权、保密、免责、赔偿、法律适用与争议解决等）在协议终止后继续有效。

11. 法律适用与争议解决

11.1 法律适用：本协议的订立、执行、解释及争议解决均适用中华人民共和国法律（不包括冲突法）。

11.2 争议解决：因本协议引起的或与本协议有关的任何争议，双方应首先通过友好协商解决。协商不成的，任何一方均有权将争议提交至[平台运营公司所在地]有管辖权的人民法院诉讼解决。

12. 其他

12.1 通知：平台向您发出的通知，可通过平台公告、电子邮件、短信、站内信等方式进行。该等通知在发送之日即视为已送达。

12.2 可分割性：如本协议的任何条款被认定为无效或不可执行，该条款应被视为可分割的，不影响其余条款的效力。

12.3 标题：本协议中的标题仅为方便阅读而设，不影响本协议的解释。

12.4 完整协议：本协议（包括平台规则和隐私政策）构成您与平台之间就服务达成的完整协议，取代任何先前的口头或书面协议。

再次提醒您仔细阅读本协议，特别是加粗条款，并在确认完全理解后开始使用我们的服务。

（全文完。位置：`site/chunks/232.84dbe3f7.js`，组件 `UserAgreement`，模块 58；以上 98 段文本为该组件内全部中文字符串，按代码顺序抄录，无删节。注：代码里 11.2 的「[平台运营公司所在地]」原文即带方括号占位符，未写具体城市。）

## 5. 充值（chunk 695 + 882）

### 5.1 `GET /Recharge/getRechargeInfo` 返回字段

无参数。返回 `data` 读到的字段：`rechargeMoney`（数组，预设档位）、`payType`（数组，支付方式）。单项字段：

- `rechargeMoney[]`：`id`、`price`（档位金额；渲染为「￥{price}」）。
- `payType[]`：`id`、`title`、`image`（图标 URL）。

除以上字段外是否还有：未确认。支付方式只展示，无选择 UI；提交固定用 `payType[0].id`（第一个渠道）。

### 5.2 创建充值订单

- 预设档位：`POST /Recharge/createRecharge {moneyId, payType}`，其中 `moneyId` 为选中档位的 `id`，`payType` 为 `payType[0].id`。
- 自定义金额：`POST /Recharge/createCustomRecharge {money, payType}`，其中 `money` 为输入金额，`payType` 同为 `payType[0].id`。
- 自定义金额输入框：`type:"number", min:"1", max:"9999", maxlength:"4"`，placeholder「自定义金额」；失焦时若有输入则选中自定义、取消预设选中。
- 提交校验：未选任何金额（`I.value===0`）→「请选择充值金额！」；自定义金额 `<1`（且未选预设）→「请输入大于0的自定义金额！」。
- 成功返回 `data.payUrl`：为空弹「支付失败，请重试」；非空则整页跳转 `window.location.href = payUrl`（站外 H5 支付），并调 `getUserInfo()` 刷新余额。`payUrl` 跳去哪个支付网关、回跳参数、`pay_id` 如何生成：未确认（需走一遍真实充值才知道）。

### 5.3 充值规则文案（原文，页面「用户账户充值规则」区）

1. 充值后，金额只可用于广告投放
2. 若您的账户存在欠费，充值后我们会自动还清欠费部分
3. 若充值未到账，您可以联系开放账号的运营处理
4. 本平台为专业的广告流量投放服务平台，并非资金存储、理财或信用卡套现工具，严格禁止任何形式的信用卡套现、花呗套现、利用平台进行资金非法流转等行为，一经发现，平台将依法配合相关部门进行法律追责!（原文第 4 条前有一个空格，即「 4.本平台……」）

### 5.4 充值成功页 `/paySuccess`（chunk 882）

- 取路由 query `pay_id`；无 `pay_id` 弹「缺少支付参数」。
- `GET /Recharge/getPayStatus {id}`（`id` 即 `pay_id`），每 2 秒轮询一次（成功后停止轮询并开始 5 秒倒计时）。
- 返回 `data.status`：`"1"` 为支付成功，显示「充值成功, {N}秒后自动返回首页」，5 秒后回首页（`replace("/")`）；`status` 为其他真值时弹「查询支付状态失败」；网络异常弹「网络错误，请稍后重试」（控制台同时打印「获取支付状态出错:」）。
- `getPayStatus` 返回除 `status` 外是否还有字段：未确认。
- 未支付时页面显示：「支付中...」「请稍候，正在确认支付结果」。

## 6. 提现与邀请（chunk 356、615、866）

### 6.1 `POST /User/withdrawBalance` 全部参数与校验顺序

表单对象初始值：`{money:"", mobile:"", name:"", code:""}`；提交时再加 `type` 字段。全部参数名：`money`（提现金额）、`mobile`（到账支付宝账号）、`name`（支付宝账号实名）、`code`（短信验证码）、`type`（`"1"` 余额提现 / `"2"` 返利提现）。

`type` 的取值：从邀请页带 `?type=fltx222` 进来时为 `"2"`，否则为 `"1"`。

校验顺序（`nn` 函数，原文，顺序即代码顺序）：

1. `money` 为空 →「请输入提现金额」
2. `mobile` 为空 →「请输入支付宝账号」
3. `mobile` 为空 →「请输入支付宝账号实名」（注意：代码 bug，第三个判断检查的仍是 `H.mobile` 而不是 `H.name`，见 §0.4；`name` 为空实际不会被拦）
4. `code` 为空 →「请输入短信验证码」
5. 取余额基准 `n`：返利模式为 `withdrawable_rebate`（保留 3 位小数），否则为 `userInfo.balance`（保留 3 位小数）。
6. `n - money >= 3` → 直接提交。
7. 否则若 `money - n > 0` →「提现金额不能大于账户余额」。
8. 否则（金额 ≤ 余额但提现后余额 <3）→ 弹二次确认框（标题「是否确认提现」，内容「提现后您的账户[余额不足]广告费用 / 广告将[全部下架]」，其中「余额不足」「全部下架」为红色），确认后提交。

提交成功：弹服务端 `msg`（成功 toast）；返利模式时刷新返利数据；调 `getUserInfo()`；清空表单并把 `type` 重置为 `"1"`。金额、账号、实名、验证码无其他前端格式校验（无正则、无长度限制）。

提现短信验证码：`POST /User/sendWithdrawSmsCode {smsType:"withdraw"}`，60 秒倒计时；成功弹「发送成功」，失败恢复发送按钮。页面显示的手机号为当前 `userInfo.mobile`（「输入短信验证码」行右侧）。

预计到账：`money - 1%`，保留 2 位小数；仅当 `userInfo.withdraw_num >= 3` 且输入了金额且非返利模式时显示：「 收取1%手续费，预计到账￥{金额}，提现金额以实际到账金额为准 」（原文前后各有一个空格）。

### 6.2 提现规则文案（原文，页面「提现规则说明」弹窗）

余额提现模式（`type` 不为 `fltx222`）：

1. 单次提现金额最少为1元最多50元，每天最多[提现一次]（其中「提现一次」为蓝色）
2. 前三次免费提现，之后每次提现[收取1%手续费]；（其中「收取1%手续费」为蓝色，句末为中文分号）
3. 提现后预计5-10分钟内到账（如提现遇到高峰期，提现可能延迟，我们会在一个工作日内处理，请耐心等待）
4. 提现金额将会以官方转账的形式直接发放到您的支付宝账户，请务必使用可正常收款的支付宝账号，以免造成提现失败

返利提现模式（`type==fltx222`）：只有上面第 3、4 两条（编号仍为 1、2）。

### 6.3 `GET /User/withdrawRebatesAccount` 返回项字段

无参数（调用时不传参）。返回 `data` 为数组，单项读到的字段：`id`、`rebate_account`（支付宝账号）、`name`（实名）、`is_default`。除以上字段外单项是否还有字段：未确认。

提现页进页即调该接口，有数据时自动取第一条填账号与实名（`H.mobile=data[0].rebate_account, H.name=data[0].name`）。

### 6.4 提现账号管理（chunk 615）

- 新增：`POST /User/addRebatesAccount {name, rebate_account, is_default:1}`，成功「添加成功」。
- 编辑：`POST /User/editRebatesAccount {name, rebate_account, is_default:1, id}`，成功「修改成功」。
- 删除：`POST /User/delRebatesAccount {id}`，先弹确认框（标题「警告」，内容「确定删除吗？」），成功「删除成功」。
- 保存时 `is_default` 恒为 1；新增/编辑弹窗不校验账号、实名非空（直接提交）。
- 列表每行显示 `rebate_account` + `name` +「默认」标签（该标签无条件渲染，不判断 `is_default`）；空态「暂无数据」；「新增账号」按钮只在列表为空时渲染（见 §0.4）。

### 6.5 邀请页 `GET /PutTask/inviteList` 返回字段

请求：`{page, pageSize:10}`。返回 `data` 读到的字段：`list[]`、`total`（首次加载用）、`totalCount`（翻页加载用，两处不一致，见 §0.4）、`withdrawable_rebate`（可提取返利）、`rebate_rebate`（累计返利）。除以上字段外是否还有：未确认；`total` 与 `totalCount` 以哪个为准：未确认（代码首次赋值用 `total`，翻页赋值用 `totalCount`；若服务端只返回其中一个，另一处会得到 `undefined`）。

好友项（`list[]`）读到的字段：`id`、`mobile`（手机号）、`total_rebate`（已返利金额）。渲染：`total_rebate!=0` 显示「 已返利：￥{total_rebate}」，否则显示「待消费」。除以上字段外好友项是否还有字段：未确认。

提现页也调 `inviteList {page:1, pageSize:10}` 取 `withdrawable_rebate` 与 `rebate_rebate`（返利模式余额基准与展示用）。

### 6.6 邀请规则与复制链接文案（原文）

- 邀请链接：`{origin}/#/home?inviteId={user_id}`。
- 复制：iOS 且支持 `navigator.clipboard` 且为安全上下文时用 `clipboard.writeText`，否则用隐藏 `textarea` + `document.execCommand("copy")` 兜底；非 iOS 同样用 textarea 兜底。成功「链接已复制到剪贴板」；clipboard 失败「链接复制失败」+ `JSON.stringify(err)`；兜底失败「复制失败」。
- 提取按钮 → `/withdraw?type=fltx222`。
- 规则弹窗（标题「邀请好友规则」，原文）：
  1. 复制邀请链接发送给好友，好友通过链接注册即可添加为好友，注：一个用户只能被邀请成功一次；
  2. 当好友在首次消费时，可以获得1元赏金；返利金额大于1元时可以提现到支付宝，每天最多可提取一次。（原文第 2 条末尾有一个空格）
- 页面标题：「提取返利(元)」「累计返利(元)」「邀请好友」「复制邀请链接」「规则」「我的好友」；无更多时「没有更多了」。

## 7. 明细、详情、统计、常见问题

### 7.1 明细 `GET /Recharge/consumeRecord`（chunk 891）

请求：`{page, pageSize:20, startTime, endTime}`，`startTime/endTime` 为 `YYYY-MM-DD`（日期区间选择器，可同日）。返回 `{totalCount, list[]}`；无限滚动，每页 20 条。

`list[]` 每项读到的全部字段：`type`、`type_str`、`money`、`create_time`、`correlation_id`、`click_num`、`cpc_unit_price`。渲染：

- 每条显示 `type_str` + 金额（`money>=0` 显示 `+￥`，否则 `-￥`，绝对值保留 3 位小数，正负着色）。
- `type==12` 时多显示四行：「ID：{correlation_id}」「时间：{create_time}」「投放量：{click_num}」「投放均价：￥{cpc_unit_price}」。
- 其他 `type` 只显示「时间：{create_time}」。
- 空态「暂无相关记录」；无更多时「没有更多了~」，`totalCount==0` 时 finished 文案为空字符串。

除以上字段外单项是否还有字段：未确认；`type` 各数值的含义（除 12 外）：未确认（代码只对 12 做分支）。

### 7.2 详情 `GET /PutTask/getLinkConsume`（chunk 988）

请求：`{page, pageSize:20, id}`（`id` 取自路由 query）。返回 `{totalCount, list[]}`；无限滚动，每页 20 条。

`list[]` 每项读到的全部字段：`day_time`（时间）、`money`（金额，显示 `￥{money}`，不做 toFixed）、`click_num`（落地量）。页面顶部显示路由 query 的广告名称与 ID（「广告名称: {name}」「ID：{id}」），标题「累计详情」；空态「暂无相关记录」；无更多时「没有更多了~」。除以上三个字段外单项是否还有字段：未确认。

### 7.3 统计页（chunk 75 + 985，PC 布局）

#### 7.3.1 `GET /Agent/TopData` 返回字段

请求：`{keyword, start, end}`（`start/end` 为 `YYYY-MM-DD`，来自日期范围选择器）。返回 `data` 读到的字段（初始对象列出的 10 个 + 渲染用到的 1 个，共 11 个）：`create_count`（创建广告数）、`wait_count`（等待投放）、`put_count`（投放中）、`complete_count`（已完成）、`click_count`（累计落地量）、`flow_consume`（累计消耗金额）、`ratio_create_count`、`ratio_complete_count`、`ratio_click_count`、`ratio_flow_consume`（四项「较上周期」百分比，`>0` 红色 `#f53f3f` + 上升箭头，`<0` 绿色 `#22c147` + 下降箭头，渲染为 `{ratio}%`）、`balance`（账户余额，第 7 张卡片用 `s.value.balance ?? 0`，不在初始对象里）。除以上 11 个字段外是否还有：未确认。

顶部 7 张卡片点击切 tab：创建广告数（`type=""`）、等待投放（`"wait"`）、投放中（`"put"`）、已完成（`"complete"`）、累计落地量（`"load"`）、累计消耗金额（`"load"`，与落地量相同）、账户余额（无点击）。

#### 7.3.2 `GET /Agent/list` 返回项字段

请求：`{keyword, start, end, type, page, page_size}`（`page_size` 默认 10，可选 10/20/50/100）。`type` 切 tab 时传入，`"consume"` 会被改写成 `"load"`（代码：`"consume"===e&&(c.value="load")`）。返回 `{list[], totalCount}`。

行字段（表格列原样）：`id`（ID）、`name`（广告名称）、`create_time`（创建时间）、`put_num`（投放数量）、`click_flow`（落地量）、`consume_flow`（消耗总额，显示 `￥{consume_flow}`）、`put_status_str`（广告状态）、操作「明细」。除以上字段外行是否还有字段：未确认。

#### 7.3.3 `GET /Agent/listInfo` 返回项字段

请求：`{keyword, start, end, link_id}`（`link_id` 为行 `id`）。返回 `data` 为数组，直接做表格数据源。单项读到的字段：`create_time`（扣费时间）、`click_num`（落地量）、`money`（消耗金额，显示 `￥{money}`）。弹窗标题「明细」，宽 820，按钮「我知道了」。除以上字段外单项是否还有字段：未确认；失败时控制台打印「获取明细失败:」。

#### 7.3.4 下载报表 `GET /Agent/download`

不走 axios：`window.open(`${window.location.origin}/Agent/download?${queryString}`, "_blank")`。query 参数：`keyword, start, end, type`（与列表筛选相同），自拼编码：`%`→`%25`、`+`→`%2B`、空格→`%20`、`/`→`%2F`、`?`→`%3F`、`&`→`%26`、`=`→`%3D`、`#`→`%23`，`key=value` 间用 `&` 连接。不带 token 请求头，鉴权方式与返回文件格式：未确认。

#### 7.3.5 统计页布局与顶部栏（chunk 985）

- 左侧 200px 菜单只有「数据总览」一项（`path:"/statistics"`）。
- 顶部栏：修改密码、退出。退出调 `GET /Login/logout`，成功清 token → `/AgentLogin`。
- 修改密码弹窗（宽 730）：字段 `old_password, password, password_again`（label「请输入原密码:」「请设置新密码:」「请确认密码:」），校验文案（Element Plus error 提示）：「请输入原密码」「请输入新密码」「请再次输入新密码」；调 `POST /User/restPassword`；成功后关弹窗并显示成功框：「密码修改成功！」「请重新登录」，按钮「立即登录」→ 调 logout → `/AgentLogin`。新旧密码相同提示为死代码，见 §0.3。

### 7.4 常见问题（chunk 143、280）

- `GET /Public/getList`：无参数（函数签名带参但调用不传）。返回 `data.list[]`，单项读到的字段：`id`、`title`、`content`（HTML）。除以上字段外是否还有：未确认。
- 列表页：标题行只显示 `title`；点击把整条存进 `userInfo.problemItem` → `/problemDetail`；支持 `?id=` 直接打开某条（进页先把路由 replace 成 `/problem` 去掉 query，再拉列表、按 `id` 匹配打开）。
- 详情页：无接口，读 store 里的 `problemItem`，显示 `title` + `content` 的 HTML（`innerHTML` 渲染），渲染前做一串字符串替换做移动端适配：首个 `<div>` 加 `overflow:hidden;width: 698px!important`；`<p style="text-align: center;">` 改宽 698px；`<strong>` 加 `font-size: 30px;width: 698px`；`font-size: 12.0px` 的 span 改 15px 宽 698px；`width: 790.0px/395.0px/325.0px` 改 698px；`width: 256.0px;` 改 `width: 33%`；`width: 100.0%;` 改 698px；`<img>` 加 `display:block;max-width:100%!important;height:auto!important;margin:0;padding:0;vertical-align:top;` 并删 `alt`、加 `mode="widthFix"`；`<td>` 加 `width:auto!important;display:inline-block`；删 `zoom:` 与 `white-space: break-spaces;` 样式。

## 8. 登录（chunk 107、340、570、141、335，API 模块 `app.js` 7149）

### 8.1 `POST /Login/login` 成功返回 `data` 的全部字段（代码读到的）

成功时代码读到的字段共 4 个：`token`、`new_user`、`is_agent`、`is_inviter`。除这 4 个外 `data` 是否还有字段：未确认（代码只读这 4 个）。

成功后流程（代码原样）：`localStorage.setItem("token", o.data.token)`，删 `inviteId`/`ownerId`，调 `getUserInfo()`；`new_user==1` → `/bindPassword`；`is_agent==1` → `/statistics`；`is_inviter` 为真时弹「邀请失败，只能邀请新用户」（仍继续跳转）；带 `?goto=` 则跳 `goto`，否则回 `/`（即首页）。`code==203` 时刷新图文验证码；其他非 200 走响应拦截器弹 `msg`。

### 8.2 登录提交参数（两种模式互斥）

表单对象：`{mobile:"", password:"", code:"", captcha_code:"", captcha_key:""}`，另有条件字段 `inviter`、`owner_id`（localStorage 里有且不为 `""`/`"undefined"` 时才带上）。

- 密码登录（默认）：提交前 `delete G.code`；校验顺序：手机号为空 →「请输入手机号码！」；密码为空 →「请输入密码！」；图文验证码为空 →「请输入图文验证码！」；未勾选协议 →「请阅读并勾选用户协议！」。提交字段：`{mobile, password, captcha_code, captcha_key, inviter?, owner_id?}`。
- 短信验证码登录（底部「其它登录方式」切换）：提交前 `delete G.password`；校验顺序：手机号为空 →「请输入手机号码！」；短信验证码为空 →「请输入验证码！」；未勾选协议 →「请阅读并勾选用户协议！」（不校验图文验证码非空，见 §0.4）。提交字段：`{mobile, code, captcha_code, captcha_key, inviter?, owner_id?}`。
- 输入框限制：手机号 `maxlength:"11"`（`type:"tel"`）、密码 `maxlength:"20"`、图文验证码 `maxlength:"6"`、短信验证码 `maxlength:"8"`。
- 协议勾选：文案「我已阅读并同意《用户协议》」，点《用户协议》打开协议弹窗（chunk 232，见 §4）；登录按钮「登录」；底部「忘记密码?」「新用户注册」；切换按钮文案初始为「验证码登录」，切到验证码模式后变为「密码登录」。

### 8.3 图文验证码 `GET /login/getCaptcha`

无参数。返回 `{image, key}`。代码用法：`W.value = e.data.image` 直接赋给 `<img src>`，`G.captcha_key = e.data.key`；点图刷新；失败弹「图文验证码获取失败，请重试！」。

`image` 的格式：**未确认**。代码里没有给 `image` 拼任何前缀（如 `data:image/...;base64,`），是原样赋给 `img src` 的；静态代码无法判断服务端返回的是 data URI、完整 URL 还是裸 base64——若是裸 base64 则按此代码无法显示。需实测一次响应体才能定。`key` 的用途：随登录/注册/发码提交（`captcha_key`）。

### 8.4 发短信验证码

- 登录/注册共用 `POST /Login/sendSmsCode {mobile, captcha_code, captcha_key, smsType:"register"}`；忘记密码用 `POST /Login/resetPwdSmsCode`，参数名完全相同（`{mobile, captcha_code, captcha_key, smsType:"register"}`）。
- 发送前校验：登录页先校验手机号与图文验证码非空（见 §8.2 的 `T` 函数）；注册页同样先校验手机号与图文验证码非空；忘记密码页只校验手机号非空（见 §0.4）。
- 倒计时 60 秒，按钮文案「{N}秒后重新获取」；成功弹服务端 `msg`；失败刷新图文验证码并恢复发送按钮。

### 8.5 注册 `POST /Login/register`

提交对象：`{mobile, password, code, againPassword, captcha_code, captcha_key, inviter?, owner_id?}`（`inviter`/`owner_id` 取值规则与登录相同）。提交前校验只有两项：手机号为空 →「请输入手机号码！」；未勾选协议 →「请阅读并勾选用户协议！」（不校验密码、确认密码、短信验证码非空，不校验两次密码一致，见 §0.4）。成功：`is_inviter` 为真弹「邀请失败，只能邀请新用户」；弹框标题「提示」、内容「注册成功」、按钮「立即登录」→ `/login`。注册成功不写 token、不自动登录。`code==203` 时清空图文验证码并刷新。

### 8.6 忘记密码 `POST /Login/resetPwdByMobile`

提交整个表单对象：`{mobile, password, code, password_again, captcha_code, captcha_key}`。校验顺序：手机号 →「请输入手机号码！」；短信验证码 →「请输入验证码！」；新密码 →「请输入密码！」；确认新密码 →「请确认新密码！」（不校验两次密码一致）。成功弹框标题「提示」、内容「密码重置成功」、按钮「立即登录」→ `/login`。`code==203` 时清空图文验证码并刷新。已登录用户进该页时不显示「已有账号，立即登录」行。

### 8.7 修改密码 `POST /User/restPassword`（chunk 141）

提交：`{old_password, password, password_again}`（各 `maxlength:"20"`）。校验顺序：当前密码 →「请输入当前密码！」；新密码 →「请输入密码！」；确认新密码 →「请确认新密码！」。成功弹框标题「提示」、内容「密码重置成功」（与忘记密码页同一句）、按钮「立即登录」→ 调 `GET /Login/logout` → 清 token → `/login`。页内有「忘记密码？」入口 → `/forgetPassword`。

### 8.8 绑定密码 `POST /User/bindPassword`（chunk 335）

提交：`{password, password_again}`（各 `maxlength:"20"`）。校验：密码空 →「请输入密码！」；确认密码空 →「请确认密码！」（不校验两次一致）。成功弹服务端 `msg` → 回 `/`。右上角「跳过」直接回 `/`。页面标题栏写的是「登录」，内容标题「设置密码」，按钮「设置密码」。

### 8.9 免密登录 `GET /Login/HelpUserpasswordFree`

路由守卫（`app.js`）：任何页面带 `?key=` 时先调它，参数 `{key}`。成功（`code==200`）后调 `getUserInfo()`，并把 `key` 从地址栏去掉（`router.replace` 去掉 `key` 参数后的路径）再进页；失败返回 `false`。

**成功后代码里到底有没有写 token：再核过，没有。** `secretLogin` 函数（`app.js` 模块 798 的 `o`）成功分支里只有 `t()`（即 `getUserInfo`）和路由 replace，没有任何 `localStorage.setItem("token", …)`；全站 grep `setItem("token"` 只有登录页（chunk 107）与代理登录页（chunk 682）两处。因此 token 如何落地：**未确认**（可能靠服务端 Set-Cookie，需实测响应头与后续请求是否带 token）。另注意：带 `?key=` 的导航里守卫没有调 `next()`，是靠 `secretLogin` 成功后的 `router.replace` 触发新导航；失败时导航会挂起（无 `next` 调用），该行为是否符合预期：未确认。

## 9. 弹窗与规则文案原文

### 9.1 广告弹窗（见 §3.5）

- 展示规则：每天一次（`AdtimeDay` 存当天 0 点时间戳，24 小时内不再弹）；全部广告 3 秒自动轮播；点击先记 `adClickLog` 再按 `extra_data` 跳转。
- 弹窗本身无标题文案，只有广告图片轮播。

### 9.2 客服弹窗（首页「联系客服」，原文）

- 标题：「 联系客服 」（原文前后有空格）。
- 二维码图：`userInfo.xht_customer_service`（URL），下方文字「长按图片保存到本地」。
- 「添加说明」三行：
  1. 长按保存二维码或点击下方加入“QQ群”
  2. 有疑问请咨询群管理：客服晴儿
  3. 客服在线时间：工作日9：00-18：00（原文用中文冒号与全角数字）
- 按钮「加入QQ群」，链接取 `userInfo.xht_qq_service`（`href` 直接跳转）。
- 首页设置抽屉（齿轮「设置」）四项：「 提现账号」「 联系客服」「 修改密码」「 退出登录」；客服弹窗从抽屉与快捷入口都能打开。

### 9.3 首页余额 <3 弹窗（通用弹窗，三种内容，原文）

弹窗标题固定为「余额不足啦」，按钮为「去充值」（余额不足场景）或「取消/确认」（其他场景，见下）。

- `has_pause_task==1`（进首页时触发）：「小主，您的余额不足3元,广告已被系统暂停」「充值后系统将自动为您继续投放！！」（逗号为英文逗号，句末两个感叹号）。此时弹窗有关闭按钮与「取消」按钮（`has_pause_task` 为真时显示取消），点「去充值」跳 `/recharge`。
- 继续投放被拦（余额 <3 且 `put_status==11`）：「小主，您的余额不足3元」「不能继续开启投放咯，先去充值吧」。
- 再来一单多任务拦截（`checkMultiTask.multi` 为真）：「您还有{task_count}条广告未投放哦」「余额不足了，充值后再继续创建吧」。
- 卡片上 `put_status==11` 时状态文案直接显示「余额不足3元」，下方另有一行红色「暂停中」。

### 9.4 优先抢量弹窗排队文案（首页与新增投放页共用组件，三档，原文）

- `wait==0`：「前方暂无排队,可马上投放」
- `wait - queue_num_notice <= 0`：「前方等待 {wait} 条链接,等待时间较短 」（原文末尾有空格）
- `wait - queue_num_notice > 0`：「 前方还有 {wait} 条链接，等待时间长，加价可加快投放 」（原文首尾有空格）

注：新增投放页内联版（非弹窗）的三档文字与此略有不同（第一档为「 前方暂无排队链接,可马上投放 」，其余两档相同），见 §2.6。

### 9.5 提现规则文案

见 §6.2（余额模式 4 条、返利模式 2 条，原文）。

### 9.6 充值规则文案

见 §5.3（4 条，原文）。

### 9.7 邀请规则文案

见 §6.6（2 条，原文）。

### 9.8 其他弹窗原文

- 取消投放确认：「确认要取消投放吗？」，按钮「关闭」「确定」。
- 加速投放确认：「需补{差价}元差价，是否切换{档位名}投放？」（差价 = 新档位 `money` − 本条 `cpa_money`）。
- 提现二次确认：标题「是否确认提现」，内容「提现后您的账户[余额不足]广告费用」「广告将[全部下架]」（方括号内为红色）。
- 删除提现账号：标题「警告」，内容「确定删除吗？」。
- 注册成功：标题「提示」，内容「注册成功」，按钮「立即登录」。
- 密码重置成功（忘记密码/修改密码共用）：标题「提示」，内容「密码重置成功」，按钮「立即登录」。
- 统计页修改密码成功：标题无（成功框），内容「密码修改成功！」「请重新登录」，按钮「立即登录」。
- 登录失效（全局拦截器）：「登录失效，请重新登录」。
- 请求超时（全局拦截器）：「请求超时，请刷新页面稍后重试」。

## 10. 新增投放页全部校验文案原文（逐条，含触发条件）

以下为 chunk 233 新增投放页（含批量弹窗）出现过的全部 toast/弹窗原文，按触发场景分组；其中 §2.5、§2.6 已列过的此处汇总重列一遍，不再展开条件细节：

**链接与名字（提交 `Qe`，顺序见 §2.5）**

- 「请输入https://m.tb.cn/h.开头的链接」（type 10）
- 「请输入https://ur.alipay.com/开头的链接」（type 12）
- 「请选择投放时间范围」（CPA 且 `is_date==1` 且无时间范围）
- 「请选择投放数量」（CPA 且无 `limit_num`）
- 「请输入生活号主页分享链接」（type 60 且无 `home_url`）
- 「请输入名字」

**批量创建按钮前置校验（`Le`）**

- 「请输入名字」
- 「请输入投放日期」
- 「请选择投放时间范围」

**时间范围（`_e`/`Ce`）**

- 「结束时间必须晚于开始时间」
- 「时间范围不能重叠」
- 「已添加时间范围」
- 「请至少选择一个时间范围」

**竞价（`Te`，新增投放页优先抢量确认）**

- 「竞价金额不能小于等于0」
- 「竞价金额不能小于{cpc_put_money}」
- 「小数点后最多只能输入{n}位」

**地区与日期**

- 「请选择地区」（地区弹窗确认时未选任何地区）
- 「请先选投放日期」（未选投放日期时点「优先抢量」）
- 「请选择投放日期结束时间」（再次投放、CPC（`2==m.put_type`）、且 `is_date!=1`、且 `time_list` 为空、且无 `end_time` 时提交）

**类型与状态**

- 「该类型已下架」（编辑进入时类型不在 `getPutType` 列表里；另见 §0.4 的抛错问题）
- 「添加成功」（新建成功）
- 「保存成功」（编辑成功）
- 「取消成功」（页内取消投放成功）

**批量弹窗（`batch-creat-dialog`）**

- 「最多只能添加30条数据」
- 「请先输入正确的链接和投放速度」
- 「请先输入正确的链接和投放量」
- 「数据不能为空」
- 「当前数据超过30条，仅处理前30条」
- 「格式错误，请删除后重新上传!」
- 「确定要删除选中的 N 条数据吗？」（标题「提示」）
- 「选中的数据已清除」
- 「已取消删除」
- 「请先选择要清除的数据」
- 「文件已删除」
- 「{successNum}条创建成功，{errorNum}条创建失败」
- 「上传中，请稍后...」（提交遮罩）

**费用说明（非校验，页面常驻文案，见 §2.4）**

- CPC：「投放费用按照具体落地量收费，投放过程中的广告需要确保账户余额大于5元，否则会暂停投放」
- CPA 且 `across=="1"`：「1. {档位名}投放收费{金额}元，……。 若您投放广告后再升级投放速度，只需支付差价金额。」+「2.广告费提前预扣，若当天未投放完成， 顺延至第二天。」
- CPA 且 `across!="1"`：「广告费提前预扣，若当天未投放完成， 投放金额自动退回账户余额。」

## 11. 其他抠到的细节

### 11.1 `GET /User/getUserInfo` 返回字段（代码读到的）

无参数。store 默认值：`{user_id:"", mobile:"", balance:"0", total_expend:"", total_put:"", status:"", xht_customer_service:"", problemItem:{}, editHandle:false}`；成功后整个 `userInfo` 被 `t.data` 替换。

代码各处读到的字段：`user_id`（邀请链接、广告点击 `userId`）、`mobile`（首页顶部显示，直接渲染未做掩码；提现页短信验证码行显示）、`balance`（余额，3 位小数）、`total_expend`、`total_put`（只在默认值里出现，正文代码未读到使用处）、`status`（同上，只在默认值里出现）、`xht_customer_service`（客服二维码图 URL）、`xht_qq_service`（加 QQ 群链接；不在默认值里）、`withdraw_num`（已提现次数，提现页判断 `>=3` 时显示 1% 手续费提示；不在默认值里）、`problemItem`（常见问题详情缓存）、`editHandle`（编辑返回首页后定位重拉的标记）。

除以上字段外 `getUserInfo` 是否还返回其他字段：未确认。`total_expend/total_put/status` 的具体含义：未确认（代码未使用）。

### 11.2 邀请参数的存取

首页挂载时：未登录（无 token）且 URL 带 `?inviteId=` 则存 `localStorage.inviteId`，带 `?owner_id=` 则存 `localStorage.ownerId`；登录/注册提交时若存在且不为 `""`/`"undefined"` 则作为 `inviter`/`owner_id` 带上，成功后删除。

### 11.3 代理登录（chunk 682）

- 页面为 PC 端 Element Plus 表单：账号（`mobile`）+ 密码（`password`）+「记住密码」复选框；登录 `POST /Agent/login {mobile, password}`。
- 成功：写 token、调 `getUserInfo()`；`new_user==1` → `/bindPassword`，`is_agent==1` → `/statistics`，带 `?goto=` 跳 `goto`，否则回 `/`。不判断 `is_inviter`。
- 记住密码：勾选时 `localStorage.username` 存手机号明文，`localStorage.password` 存 CryptoJS AES 加密后的密码（口令硬编码 `mySecretKey123`，见 §0.4）；下次进页自动解密回填并勾选；不勾选时删除这两项。原生 App 改用 Keychain。
- 校验：账号为空弹「请输入账号」，密码为空弹「请输入密码」（Element Plus error 提示；注意代码写法是 `r.value.mobile||h.nk.error(...)`，即空值时才弹提示，但不阻止继续提交——与移动端各页的 `return void(...)` 不同）。

### 11.4 路由守卫与登录态

- `app.js` 全局 `beforeEach`：任何页面带 `?key=` 时先调免密登录（见 §8.9），否则设置标题「趣好推」后放行。
- 未登录进首页：首页挂载时会调 `getPutType`、`getListStatus`、`taskStatistics`、`PutTask/list`、`getUserInfo`、`helpAdLists`，任一返回 `-2000` 即弹「登录失效，请重新登录」并跳 `/login`（即审计说的「闪一下首页再跳登录页」的机制）。
- 首页组件 KeepAlive 缓存（路由 meta `KeepAlive:true`）；除统计/代理登录页外 `main` 挂 `pc-layout` 样式。
- 移动端判定：UA 含 `android` / `iphone|ipad|ipod` / `windows phone` / `blackberry` / `opera mini`；根字体按 375 宽换算（>768px 时系数 1，移动端最高 2 倍）。
- 首页返回顶部吸顶：滚动 >100px 时「投放历史」标题栏吸顶（`content-title-sticky`）。

### 11.5 首页其他行为

- 顶部：头像（固定本地图）+ 手机号 + 设置抽屉；账户余额（元）+「提现」入口；「明细」「充值」按钮；四个快捷入口：资金明细、常见问题、邀请赚钱、联系客服。
- 三数卡片：今日投放数 / 投放中 / 已完成（`taskStatistics`）。
- 搜索框 + 三组筛选（投放速度/订单状态/投放类型）+ 日期快捷筛（昨日/今日）+ 日期区间选择器（可同日）。
- 编辑返回后按 id 定位所在页重拉该页（`editHandle` 流程：按旧列表下标算页码 `Math.floor(index/10)+1`，拉该页后按 id 合并更新）。
- 广告轮播：`van-swipe`，`autoplay:3000`。

## 12. 未确认清单（逐项 + 原因）

以下条目均未从静态代码确认，**原生 App 开发时不许按猜测填写**，需登录后实测或向服务端确认：

1. `POST /Login/login` 成功 `data` 除 `token/new_user/is_agent/is_inviter` 外是否还有字段——代码只读这 4 个，其余字段不存在于前端引用中。
2. `GET /login/getCaptcha` 返回 `image` 的格式（data URI / 完整 URL / 裸 base64）——代码原样赋给 `img src`，未拼前缀，静态无法判断。
3. `GET /Login/HelpUserpasswordFree` 成功后 token 如何落地——代码里成功分支没有任何 `localStorage.setItem("token", …)`；可能靠服务端 Set-Cookie，需实测响应头与后续请求。
4. `put_status` 各数值（1/2/3/4/6/7/8/9/10/11 等）的中文含义——服务端字典下发，前端只硬编码了 11（余额不足 3 元）、2（排队人数）、3（投放中，显示暂停按钮）、7（暂停中，显示继续按钮）的显示。
5. `GET /PutTask/getPutType` 单项除 §2.3 所列 15 个字段外是否还有字段——代码只读这些。
6. `POST /PutTask/getListStatus` 单项除 `label/value/bg_color/color` 外是否还有字段——代码只读这 4 个。
7. `GET /User/taskStatistics` 返回除 `today/processes/finish/has_pause_task` 外是否还有字段——代码只读这 4 个。
8. `GET /PutTask/list` 单项除 §3.1 所列字段外是否还有字段——代码只读这些。
9. `GET /Recharge/consumeRecord` 单项除 `type/type_str/money/create_time/correlation_id/click_num/cpc_unit_price` 外是否还有字段；`type` 除 12 外各数值的含义——代码只对 12 做分支。
10. `GET /PutTask/getLinkConsume` 单项除 `day_time/money/click_num` 外是否还有字段——代码只读这 3 个。
11. `GET /Agent/TopData` 返回除 §7.3.1 所列 11 个字段外是否还有字段——代码只读这些。
12. `GET /Agent/list` 行除 §7.3.2 所列 7 个字段外是否还有字段——代码只读这些。
13. `GET /Agent/listInfo` 单项除 `create_time/click_num/money` 外是否还有字段——代码只读这 3 个。
14. `GET /Public/getList` 单项除 `id/title/content` 外是否还有字段——代码只读这 3 个。
15. `GET /Recharge/getRechargeInfo` 返回除 `rechargeMoney[{id,price}]`、`payType[{id,title,image}]` 外是否还有字段——代码只读这些。
16. `GET /Recharge/getPayStatus` 返回除 `status` 外是否还有字段——代码只读 `status`。
17. `GET /PutTask/inviteList` 返回除 `list/total/totalCount/withdrawable_rebate/rebate_rebate` 外是否还有字段；`total` 与 `totalCount` 以哪个为准——代码首次用 `total`、翻页用 `totalCount`，两者不一致。
18. 好友项除 `id/mobile/total_rebate` 外是否还有字段——代码只读这 3 个。
19. `GET /User/withdrawRebatesAccount` 单项除 `id/rebate_account/name/is_default` 外是否还有字段——代码只读这 4 个。
20. `GET /User/getUserInfo` 返回除 §11.1 所列字段外是否还有字段；`total_expend/total_put/status` 的具体含义——代码未使用这些字段。
21. 三份 CDN 模板 xlsx 的实际表头与列——未下载文件，只确认了代码期望的表头映射（§1.2）；模板内容是否与映射一致需下载核对。
22. `POST /PutTask/batchCreate` 失败时除 `errorNum/successNum/successLine` 外是否还有错误详情字段——代码只用这 3 个。
23. 各接口未登录时是否可调——除 `getCaptcha`（登录前必调）外，其余接口从代码看都走带 token 的 axios，服务端是否放行匿名未知；`getList`（常见问题）与 `helpAdLists`（广告弹窗）是否匿名可调需实测。
24. `GET /Agent/download` 报表下载的鉴权与文件格式——新窗口打开、不带 token 请求头，服务端如何鉴权、返回什么文件未知。
25. 支付闭环：`payUrl` 跳去哪个支付网关、回跳参数、`pay_id` 如何生成——需走一遍真实充值才知道；App 内跳外部支付页后如何回 App 待定。
26. 推广者首页形态（签到/领现金/推广任务/复制链接）——整套 JS 里无相关文案与接口，不在本次分析的 23 个分块里；可能是另一套页面/另一域名/按账号切换的服务端下发，需另行确认。
27. `across` 字段的业务语义——只确认它决定费用文案分支（`==1` 显示档位收费说明 + 顺延文案，否则显示退回文案），其本身含义代码未命名解释。
28. `queue_num_notice` 的具体数值含义——只确认它是排队数比较阈值。
29. `default_deliver` 除「逗号分隔的投放数量快捷选项」外是否还有其他用途——代码只在该处使用。
30. `cpa_put_money` 单项除 `name/money/list_order` 外是否还有字段——代码只读这 3 个。
31. `GET /Public/getRegion` 返回项除 `city_code/name` 外是否还有字段——代码只读这两个。
32. `GET /public/helpAdLists` 单项除 `id/status/image/slots/extra_data/url/path` 外是否还有字段；`slots[]` 除 `pivot.slot_id/ad_id` 外是否还有字段——代码只读这些。
33. `GET /Public/adClickLog` 返回内容——代码只判断 `code==200` 后跳转。
34. `GET /PutTask/checkMultiTask` 返回除 `multi/task_count` 外是否还有字段——代码只读这两个。
35. `POST /PutTask/getWaitRank` 返回除 `wait` 外是否还有字段——代码只读 `wait`。
36. 注册成功 `data` 除 `is_inviter` 外是否还有字段——代码只读 `is_inviter`。
37. 图文验证码图片加载失败时的行为——代码无 fallback（`src` 为空字符串时显示破图）；服务端 `image` 为空时的行为未知。
38. 首页手机号是否掩码——代码直接渲染 `userInfo.mobile` 未做处理，掩码与否取决于服务端返回值。
39. 统计页「新密码与旧密码不能相同」是否由服务端拦截——前端校验是死代码（§0.3），服务端行为未知。
40. 编辑已下架类型时 `m.type=j.value[K.value][0].type` 是否真机抛错——静态分析成立，未经真机验证。
41. `GET /Login/HelpUserpasswordFree` 失败时导航挂起问题——守卫里失败分支无 `next()` 调用，是否符合预期未知。
42. 提现页实名校验 bug（§0.4）是否服务端有兜底——前端 `name` 为空可提交，服务端是否拦截未知。
