# 重构方案：把登录切到 ipatool 的最新路径

```text
status: proposal（未动代码）
updated: 2026-11-11
branch: refactor/upstream-login，从 main 6184d65 起
goal: 用 Store runtime 里的 Apple 凭证任务构造 authenticate，Go 桥发送，Swift 只留状态机
```

## 0. 一句话

把"Swift 手写 plist + URLSession 发送"换成"Apple `AMSVerifyCredentialsTask` 构造 + Go 桥发送"。这条分支已经在仓库里移植好了（`sapbridge/internal/store/emulator/client.go:118-157`），缺的只是一个调用点。

## 1. 为什么重做，而不是继续修

- 上游 `build/upstream-head` 的登录已经被验证：2026-11-11 07:41，同一账号、同一网络，**6 秒完成整条 2FA**。
- 上游的请求不是 Go 手写的：`Parameters` 只给六个字段，真正的请求参数由 `AMSVerifyCredentialsTask` 调 `_createAuthenticateRequestParametersForAccount:` 生成，再交给 Store 编码器组装成 `AMSURLRequest`（`internal/store/emulator/client.go:106-146`）。
- 我们的仓库**已经移植了这条分支**，但全仓库没有调用点；Swift 仍然手写请求（`AppStoreClient.swift:218-293`）。
- `main` 的登录模型还是旧的，且有三处已知错误（见 §3）。

继续在旧模型上打补丁，会一直在"形态"层打转；换到上游路径是换一层，不是再改一个字段。

## 2. 目标与非目标

**目标**

1. `authenticate` 的请求由 Store runtime 构造并发送，Swift 不再拼 plist、不再算 Content-Type。
2. 2FA 语义与上游一致：`attempt` 从 1 起、码拼在密码后、挑战会话可继承。
3. 保留已经验证过的错误分类：边缘拒绝（204/301/403/404/5xx）与凭据拒绝（200 + failureType）分开。
4. 真机上拿到 `passwordToken` / `dsPersonId`，让下载链路回到已通状态。

**非目标**

- 不重写下载 / kbsync（`ent/download` 已真机通过）。
- 不在第一阶段接 anisette/AMD（那是 `feat/anisette-login` 的活，等 RP/SP 真的出现再说）。
- 不改 UI，只改错误文案的映射。
- 不合并任何现有分支；不推 main。

## 3. 基线：main 上现在是什么样

| 项 | main（6184d65） | 问题 |
| --- | --- | --- |
| `authenticate` | 内联在 `AppStoreClient.swift:169-...`，文件 2196 行 | 没有拆分；复杂度接近 lint 地板 |
| 带码请求的 `attempt` | 带码那一轮从 **2** 起（`sentAttempt = 2`，`:286-292`） | 上游从 1 起；506 已证明从 2 起会被当密码错误 |
| 入口会话处理 | 无条件 `clearPersistedCookieJar()` + 清 `capturedCookieHeader`（`:184-186`） | 带码请求会把挑战会话清掉；511 的 `itspod=7`→`17` 就是这么来的 |
| 请求构造 | Swift 拼六字段 plist，`Content-Type` 写死 urlencoded（`:218-245`） | 与上游的构造层不同；字段对但组装不在 Apple 手里 |
| 重试 | 两轮都 3 次（`:233`） | 带码也重试 3 次，会把新码拖老 |
| 错误分类 | 只有 `httpError` / `failureType` | 没有 `codeUnseen`，边缘拒绝会被说成"密码不对" |
| 模拟器凭证任务 | `client.go:118-157` 已存在 | **零调用点** |
| `storeauth` | 不存在（只在 `feat/anisette-login`） | 第一阶段不需要 |

## 4. P0 结果（2026-11-11，已在台架跑通）

记录型 transport + 假签名，不联网、不碰账号。`cmd/authnative` 输出：

```text
POST https://buy.itunes.apple.com/WebObjects/MZFinance.woa/wa/authenticate/
Accept-Encoding: br, gzip, deflate
Accept-Language: en
Content-Length: 723
Content-Type: application/x-apple-plist
User-Agent: Configurator/2.21 (Macintosh; OS X 27.0.1; 26A434) AppleWebKit/0625.2.5.11.6
X-Apple-Actionsignature: cHJvYmUtc2lnbmF0dXJl
X-Apple-Client-Application: me.majd.ipatool
X-Apple-Tz: 0

body 723 bytes, keys:
appleId, attempt, createSession, credentialSource, deviceOffersCheck,
guid, isSilentAuthentication, password, passwordSettings{free,paid}, rmp, why
```

三个结论：

1. **这条路是通的**：不需要 SAP 握手，凭证任务也能构造请求；没有 `authentication plugin is missing`。
2. **我们手写的六字段少了五个**：`createSession`、`credentialSource`、`deviceOffersCheck`、`isSilentAuthentication`、`passwordSettings`。头也少了 `Accept-Language`、`X-Apple-Client-Application`、`X-Apple-Tz`。
3. **`X-Apple-Client-Application: me.majd.ipatool` 是模拟器硬编码的**（`sapbridge/internal/store/emulator/bridge.go:2038` 的 bundleIdentifier，进程名同样叫 ipatool）。它意味着这条路径在 Apple 眼里就是上游客户端；这也是"与上游同形"最彻底的一层。

成本：台架冷启动 `machine.Open` 303 ms，Store runtime **54.8 s**（映射 9,927 个共享缓存页 19.8 s + 区域 34 s）。设备上是 ~1.2 s，台架这个数不能当设备预测。

## 5. 目标架构

```text
Swift AppStoreClient.authenticate
   │  状态机：无码 → 挑战 → 带码；重试/重定向/错误分类；日志
   │  只传：endpoint、appleId、password+code、guid、cookie、attempt
   ▼
sapbridge.Signer.AuthenticateOnce(json)         ← 新导出
   │  校验 endpoint（https + *-buy.itunes.apple.com + 固定 path）
   │  emulator.Request{
   │      Operation: "authenticate",
   │      URL, Method: POST, NoRedirects: true,
   │      Parameters: 六字段,
   │      Headers: UA + Cookie,
   │      Sign: s.Sign,
   │  }
   ▼
internal/store/emulator
   │  AMSVerifyCredentialsTask
   │  _createAuthenticateRequestParametersForAccount:
   │  Store 编码器 → AMSURLRequest → transport
   ▼
Apple edge / Store pod
   │
   ▼
返回 {status, headers, bodyBase64} → Swift 解析 plist、决定下一步
```

关键取舍：**请求构造与发送进 Go，状态机留 Swift**。理由：状态机已经在 Swift 里有日志、有 UI 钩子；把它整体搬进 Go 会同时重写错误映射和 2FA 交互，风险不成比例。

## 6. 接口契约（gomobile 安全）

gomobile c-archive 只导出值类型和 `(string, error)`，复杂结构走 JSON（`EntDownload` 已经是这个模式）。

```go
// sapbridge.go
// AuthenticateOnce performs one authenticate exchange through the Store
// runtime. It never follows redirects and never retries; the caller owns both.
func (s *Signer) AuthenticateOnce(inputJSON string) (resultJSON string, err error)
```

输入：

```json
{
  "endpoint": "https://buy.itunes.apple.com/WebObjects/MZFinance.woa/wa/authenticate/",
  "appleId": "...",
  "password": "...",          // 已含 2FA 码；Go 侧不拆分
  "guid": "001122334455",     // 12 hex
  "cookie": "itspod=...; mzf_in=...",  // 可为空
  "userAgent": "Configurator/2.21 ...",
  "timeoutMs": 30000
}
```

输出：

```json
{
  "status": 200,
  "headers": {"Content-Type": ["application/xml"], "Set-Cookie": ["..."]},
  "bodyBase64": "...",
  "url": "https://p47-buy.itunes.apple.com/..."
}
```

约束：

- **不打印 password / cookie / body**。Go 侧现有的 `[SAP]` stderr 日志不得接触这三个字段。
- endpoint 必须通过白名单：`https`、无端口或 443、host 以 `buy.itunes.apple.com` 结尾、path 去尾斜杠后等于 `/WebObjects/MZFinance.woa/wa/authenticate`。
- `attempt` **固定为 1**，不对外暴露；没有重试，也就没有从 1 加到 2 的路径。emulator 会把 `attempt`/`why` 覆盖回 Apple 生成的字典（`client.go:145-151`）。
- 运行时复用 `Signer.storeRuntime`（与 `EntDownload` 同一个），没有就 `emulator.OpenWithEngineAt` 开一次；不要为登录单独开第二个。

## 7. 实施顺序（每步都有判据）

### P0 台架探针：确认这条分支真的能构造请求 —— 已通过（2026-11-11）

- `sapbridge/cmd/authnative` 已写并跑通；记录型 transport，不联网、不碰账号。
- 结果：请求 723 bytes，Apple 生成 11 个 body 键（比手写多 5 个），并自带 `X-Apple-Client-Application` / `X-Apple-Tz` / `Accept-Language`。
- 详见 §4。

### P1 桥接与并行路径（默认关闭）

- **Go 半已完成**：`internal/sap/auth_exchange.go` 的 `AuthenticateOnce` + `sapbridge.AuthenticateOnce` 导出；单测覆盖 endpoint 白名单与 guid 解析，Windows 与 WSL 上 `go build ./...`、`go test` 均绿。
- **Swift 半已写，等待 CI**：`AppStoreClient+NativeAuth.swift`（单次交换、最多 4 跳重定向、无重试）、`SAPSigner.authenticateOnce`、诊断页开关 `nativeAuthenticate`（默认 off）、`StoreError.codeUnseen`。
- 本地能跑的检查：`scripts/check-ios15-apis.sh` 通过；`AppStoreClient.swift` 2267 行（上限 2500）；Go 单测绿。Swift 编译只有 CI 能证明。

### P2 台架 A/B：同分钟、同账号

- 前置：至少 30 分钟不发真实请求；先一次无码探测确认窗口开着。
- 一个窗口内 60 秒：上游客户端先发 → 立即用现有 `loginshape`（我们的手写形态）发同一账号（新随机 guid）。
- 这条比较的是"上游 vs 我们手写"，不是"上游 vs 新桥"——新桥还没有真实 signer 的 live 模式。
- **判过**：两条都拿到 200 挑战，或都拒绝；若上游 200 而我们拒绝，抓两边完整请求头做 diff。
- 注意：反向再做一次（我们先行），消除顺序偏倚；不许加码。

#### P2 第一次实测（2026-11-11 10:52–11:03 UTC）—— 未判定

| UTC | 客户端 | 请求 | 答案 |
| --- | --- | --- | --- |
| 10:52 | 参照（ipatool-ctl，真实 anisette 状态） | 无码 | **200 + 2FA 挑战** |
| 10:52 | 参照 + 旧码（属于已被杀掉的进程） | 带码 | 200 + BadLogin（预期） |
| 10:59 | 新桥 `AuthenticateOnce` | 无码 | **403 HTML**（边缘窗口） |
| 11:01–11:03 | 参照 + 对话框输入的新码 | 带码 | **200 + "did not complete verification"** |
| 11:28 | 参照 + 自动弹框输入的新码（送达 <10 s） | 带码 | **200 + success=true** |
| 11:31 | 新桥 `AuthenticateOnce`（无 AMD 头） | 无码 | **403 HTML** |
| 11:44 | **设备，开关 on，native 无 AMD**（run 519） | 无码 ×4（手动重试） | **204 / 404 / 404 / 403**，全部边缘 |
| 12:08 | 参照（带自己的 anisette 状态） | 无码 | **200 + 挑战** |
| 12:08 | 新桥 + 通用 anisette 头（约 60 s 旧） | 无码 | **403** |
| 12:13 | 新桥 + 同头，预热后 <1 s 送达 | 无码 | **500** |
| 12:16 | 参照（同一分钟控制） | 无码 | **200 + 挑战** |
| 12:18 | 参照 + 新码 | 带码 | **success=true** |
| 12:21 | 新桥 + bag + 新鲜头 | 无码 | **503** |
| 12:25 | 新桥 + 复用身份 + 新鲜头 | 无码 | **301 无 Location** |

结论：

- 新桥能发请求。10:53 那次挂起是 `AuthenticateOnce` 持锁后把 `s.Sign` 传进去，二次加锁死锁；已改为 `signLocked`，10:59 正常发出。
- **参照客户端用几秒内送达的新码登录成功**（11:28）。90 秒的旧码则被拒。所以"码的送达延迟"是前两次失败的直接原因，至少是其中之一。
- **新桥不带 AMD 头，连续两次无码请求都是 403**（10:59、11:31）；参照客户端带 anisette/AMD，两次无码都拿到应用答案（10:52 挑战、11:28 成功）。四次读数形成一个很强的相关：AMD 可能是原生路径过边缘的必要条件。
- 但这不是判决：窗口仍可能在两次请求之间翻转。要分开"窗口"与"AMD"，需要同一分钟内参照（带 AMD）与新桥（不带）各一次。
- 设备 run 519 复现了台架：native 请求能构造、能签名、能发出（717 B，签名 3–4 s，runtime 打开 926 ms），但四次都是边缘答案，没有一次进应用。
- **12:08–12:25 的六次台架读数把"只补头"这条路关掉了**：通用 anisette 头、新鲜头、bag、复用身份，四种组合仍然是 403/500/503/301；同一时段参照两次 200，并且用新码登录成功。差别不在头，也不在 bag。
- `StoreAMDHeaders` 在这套环境里是红的（`no Store AMD proof`）；参照的 anisette 状态是加密的（`alg/enc/p2c/p2s`），不能直接复用。参照的成功走的是它自己的、已经建立的身份 + 完整 nativeLogin 状态机。
- 因此 P5 不是"补头"，是"重写完整的 nativeLogin"：state provisioning + `RP`/`SP` 处理 + 持久化。只把 AMD 头塞进 `AuthenticateOnce` 不足以过边缘。

工具：

- `E:\tmp\ani-stage\askcode.py`：盯子进程输出，出现 `2FA code` 时写 `code.request`，等 `code`，把码喂给 stdin。
- `E:\tmp\ani-stage\ask2fa-watch.ps1`：Windows 侧轮询 `code.request`，弹 VB `InputBox`，把码写进 `code`。码不进日志、不进 shell 历史。11:28 实测：只弹一次，送达 <10 s。
- 从 WSL 直接调 Windows 侧命令被安全策略拦；监视器必须由 agent 用受控的终端工具启动。

### P3 真机一次干净尝试

- 前置：确认设备上装的是本分支的构建；旧 probe 构建留下的覆盖键本分支不读，但两种构建不要混着测。
- 打开诊断页的 `Authenticate through the Store runtime` 开关；无码请求 → 期望 200 挑战；输入新鲜码 → 期望 200 + `passwordToken`。
- **判过**：带码那一轮只出现一条 authenticate 请求；响应 200；`authenticate keys` 里有 `passwordToken(52)` 和 `dsPersonId`。
- **判负**：仍是 204/301/404/500 → 停手，回到 P2 的 diff，不要加 attempts。

### P4 收口

- 默认切到 native；删掉 Swift 手写构造、`authenticationRequestAttempts` 与这个开关。
- 更新 `docs/architecture.md` 的登录章节，删掉"手写请求"的描述。
- **判过**：删掉旧路径后，一次登录 + 一次下载都通过；`grep` 不再有 `authenticationRequestAttempts`。

### P5（可选）anisette / AMD

**2026-11-11 更新**：七件套设备抓取已验证——297.2 MiB / 6,190 次 range / 2m49s / 峰值堆 721.0 MiB / produced 166.6 MiB（174,733,872 B）。两条 Bundle 清单统一为 7，缓存 v4。资产不再是阻塞项。

只有 P0-P4 出现 `X-Apple-AMD-Action: RP/SP` 时才做：从 `feat/anisette-login` 取 `storeauth`，按上游 `nativeLogin` 的 RP/SP 分支接。**不要提前做。**

## 8. 必须保留的已验证语义（别在重写时丢掉）

| # | 语义 | 判据 |
| --- | --- | --- |
| R1 | 带码请求的 `attempt` 从 1 起 | 506：从 2 起当次即错 |
| R2 | 挑战会话可继承：Cookie + pod 只在本进程要过码时带 | 513：两端 `itspod` 一致仍是 BadLogin，但至少码送到了 |
| R3 | 带码请求只发 1 次 | 517：3 次/9 次只是让新码变老；`2c2314f` |
| R4 | 301 无 Location 视为瞬态，不是硬失败 | 517 的 301 与 508 的轮转 |
| R5 | 日志里的 cookie 必须读请求头，不读 `HTTPCookieStorage` | 511 的 `carries cookies: none` 是假象 |
| R6 | 边缘拒绝 / 凭据拒绝分开报 | 200 + `failureType` 才是凭据；204/301/HTML 不是 |
| R7 | **没有自动重试**：一次用户动作 = 一次请求 | 这是 2026-11-11 的决定；`AuthenticateOnce` 不循环，Swift 也不循环 |

## 9. 需要拍板的三个点

1. **重试机制：已决定去掉**（2026-11-11）。一次用户动作只发一次请求；204/301/404/5xx 直接报给用户，`-5000` 也不再自动换 `attempt=2`。上游的 3 次退避只作为参考记录，不实现。
2. **开关默认值**：P1-P3 默认 off，P4 后删除开关。若你希望一步到位，P1 就直接默认 on，但回退只能靠 git。
3. **anisette 时机**：方案把它放在 P5，且以"真的收到 RP/SP"为触发条件。若你要一次做完，工期与风险都要重估。

## 10. 风险与最便宜的验证

| 风险 | 最便宜的验证 | 失败后怎么办 |
| --- | --- | --- |
| profile 缺 `AMSVerifyCredentialsTask` | P0 的 dummy 请求（不联网） | 补 profile，不动 Swift |
| Apple 的凭证任务需要已登录的 `AMSAccount` | P0 打印对象/报错；再试 dummy | 用 `ephemeralAccount(nil)` 或补 account 字段 |
| 编码器不带 cookie（`setShouldSetCookieHeader: 0`） | P0 打印请求头 | Go transport 手动注入 Cookie |
| 运行时打开成本/内存 | P0 计时；设备 P3 看 RSS | 登录时复用已开的 runtime |
| 密码过桥后留在 Go 内存 | 代码审查 + 禁止日志 | 接受（开发构建），发布前随 dev-state 一起清理 |
| Swift 文件长度 | 新代码只进新文件 | `AppStoreClient+NativeAuth.swift` |

## 11. 不要重走（上一轮的尸体）

- 加 anisette/AMD 头当修复：台架上加头反而 503/204。
- pod / 会话亲和解释 2FA 失败：513 两端 `itspod` 一致仍拒。
- 301 无 Location 是客户端吞的：三客户端 + delegate 沉默已排除。
- attempts 加到 12：长阶梯把新码拖老。
- 改 guid / 重置身份：11-09 只改这一个字段，结果不变。
- `Content-Type` 改 plist：台架 3/3 空 204；518 就是被这个覆盖污染的。
- iOS 自带身份框架（route 1）：`AppleDeviceIdentity` / `CoreADI` 在设备上不存在。

## 12. 回滚

- 分支隔离：`refactor/upstream-login` 从 `main` 起，不碰 `main`。
- 开关 off = 旧路径，随时可回。
- 全量 ref 已备份：`E:\tmp\dlipa-preserve-2026-11-11\repo-all-refs.bundle`（含被删的 `probe/auth-2fa-full`）；远端仍有 `origin/probe/auth-2fa-full`。
- 真要回到旧实现：`git switch probe/auth-2fa-full`（先 fetch）或从 bundle 恢复。

## 13. 给接手 agent 的启动指令

```bash
git switch refactor/upstream-login          # 已从 main 6184d65 创建
cd sapbridge && go build ./... && go test -timeout 180s ./...
# P0：先写 cmd/authnative 的记录型 transport，不要联网、不要碰 Swift
```

三条纪律：P0 没过不要改 Swift；P2 没做不要上真机；任何时候不要加 attempts 去"试出来"。
