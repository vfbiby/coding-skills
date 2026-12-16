---
name: mt5-protocol-align
description: 当 MT9/mtapi 在 MT5（或 MT4）服务器上缺某个能力——登录被拒、读不出某信息、下单/改单/平仓/止损止盈失败，尤其券商升级服务器 build 后——用对照官方 App 的取证逆向法把缺失字段补齐。触发：MT5/MT4 协议对齐、新登录协议、Investor mode 下单失败、服务器升级后 mtapi 失效、"官方 App 能我们不能"。
---

# MT5/MT4 协议对齐

mtapi 是对 MetaTrader 私有二进制协议的**逆向实现**，不完整。券商升级服务器 build、或某功能从没实现时，官方 App 能做而 mtapi 不能。本技能把"对照官方 App 找出协议缺口并补齐 mtapi"这件事做成可复跑流程。核心产物是**改一处 mtapi 源码 + 可复现构建 + demo/实盘双验收**。

未实测的步骤与工具标为「待验证」；成熟度由实战证据定。涉及真金白银的写操作（实盘下单/改单/平仓）须所有者逐次授权，AI 自己只在 demo 上写。

## 第一步：分层定位缺口

MetaTrader 的服务器授权是**分层**的，每层可能有独立的服务器端关卡。按层确认"到哪一层开始坏"：

1. **连接/登录**：握手成功、拿到会话密钥。
2. **只读**：报价、账户、品种、历史、实时 tick。
3. **下单**（开/平市价单）。
4. **高级写**：挂单、改止损止盈、删挂单、部分平仓。

关键认知：**上一层能用不代表下一层能用**。本仓最大的坑就是——只读全通、下单却被服务器**静默拒绝**（收包不回错误、直接关 socket），因为下单需要登录握手里一个只读不校验的额外证明字段。所以"读得出"绝不等于"写得了"。先精确说出坏在哪一层、哪个操作。

## 第二步：取双方 ground truth（官方 App vs mtapi）

对**同一个账户、同一个操作**，分别抓官方 App 和 mtapi 的流量，这是全流程的基石。

- **官方 App**：iOS 模拟器跑官方 IPA（vtool 改平台 7 + ad-hoc 签名，Apple Silicon 原生 arm64），或真机。它连券商服务器走系统代理 `127.0.0.1:7899`（本机直连券商 IP 往往不通）。
- **抓包**：`tcpdump` 抓 loopback（`-i lo0 'tcp port 7899'`，sudo 经 tmux send-keys 输密码，所有者已授权）。mtapi 侧用本地转发器 `fwd.py`（本地端口 → CONNECT 代理 → 券商）把会话逼上 loopback 再抓。
- **解密**：见 [协议事实](references/protocol-facts.md)。登录帧用固定 CryptKey 的 EasyCrypt；0xFC 之后用会话流密钥（服务器 0xFC[0x1e0:+256]）的 cipher-feedback。帧格式 `[type:1][len:4 LE][pid:2][flg:2][payload]`。
- 工具参考：会话 scratchpad 的 `tools/lo.py`（loopback pcap 按 CONNECT 目标抽会话并逐帧解密）。

## 第三步：逐帧 diff —— 本法的核心技巧

把官方和 mtapi 对同一操作的客户端帧**逐字节对比**。找 **mtapi 填 0 / 填空 / 填 MD5("") 而官方填了高熵计算值**的字段——那就是缺口。

实战两例（均这样找到）：
- 新登录客户端 0xFC：mtapi 只填了 0x08 的 MD5 口令证明，0x18 的 32B 第二道证明填 0 → 下单被静默拒。
- 登录 0x0C 的指纹 tag：mtapi 填 `d41d8cd9…`（空串 MD5）而官方填真哈希。

对照时务必**同账户同操作**，否则 RequestId/时间等正常差异会淹没真正的缺口。先确认一笔**官方被服务器接受**的操作（服务器回了 0x6C/0x37 成交帧），再拿它当黄金样本。

## 第四步：逆向那个计算字段

静态 + 动态并用，弄清缺口字段怎么算出来的：

- **静态**：Ghidra headless 反编译官方二进制。本机发布包不带 mac_arm_64 反编译器，已自编（x86_64 经 Rosetta 跑）。顺"登录状态机 → 收到 0xFB 的 handler → 构造 0xFC"的调用链找 builder。脚本 `decomp_at.java`（按地址批量反编译）。
- **动态**：lldb hook 官方 App（`simctl launch --wait-for-debugger` 后 attach，`BreakpointCreateBySBAddress(ResolveFileAddress(fileaddr))`）取运行时真值、backtrace 定位 builder。
- 典型字段是 MD5/SHA256/HMAC 的拼接链（`SHA256(innerKey ‖ seed)` 这类）。具体公式、偏移、函数地址见 [协议事实](references/protocol-facts.md)。
- 注意 MCP 逆向工具（rea）在本环境常缺 `GHIDRA_INSTALL_DIR/JAVA_HOME`；用 scratchpad 自带的 Ghidra+JDK 直接跑 analyzeHeadless。

## 第五步：离线验证（不碰服务器）

**动服务器前先离线证明公式对**：用抓包里的输入（login、密码、seed、服务器 blob）重算该字段，看是否**逐字节等于官方抓包里的值**；或用重算的密钥对**官方已被接受的**请求做 HMAC，看是否匹配其 tag。

这步极其值钱：① 频繁登录会被券商限流，离线验证省登录；② 把"公式正确"和"服务器状态/包其它部分"彻底解耦，避免在服务器前瞎试。本仓的 ProtectKey 和第二道证明都是先离线坐实再上线的。

## 第六步：补丁 + 可复现构建 + pin

- 改 mtapi 源码（新登录逻辑在 `csharp-optimized/mt5api/mtapi.mt5/Connection.NewLogin.cs`）。
- 确定性构建：`git archive <commit> csharp-optimized/mt5api → 目录`，`dotnet build -c Release -p:PathMap=<目录>/=/_/`（obj 与 bin 逐字节一致、不同目录两次一致）。
- MT9 不提交 dll（git-ignored），只在 `config/mtapi-artifacts.sha256` 钉 `#@ mt5-source-commit <提交>` + dll 的 sha256；`scripts/prepare-mtapi-artifacts` 构建时按 pin 重建。改功能 = 推 mtapi 提交 + 更新这个 pin。

## 第七步：验收与上线

- **demo 验收**（可自由写）：GTC demo `GTCGlobalTrade-Demo` 账号随便开平；验操作闭环（开→成交回执→平），并把 mtapi 发出的包与官方抓包逐字节比对、自签 HMAC 自洽。
- **实盘回归**（只读，严禁写）：登录改的是**所有新协议账户共用的路径**，上线前必须用实盘号跑一遍**只读**（连接/账户/历史/实时 tick/K线），确认没破坏只读。官方 App 本就总发这些字段，补齐只会更正确。实盘下单测试由所有者在真机上自己做。
- **真机**：构建装机见记忆 `mt9-ios-device-install`；装完由所有者在手机上验写操作。
- 合并推送 + 更新 issue/记忆。

## 关键陷阱（都踩过）

- **TCP 重组静默截断**：loopback 抓包里乱序/重传会让简单重组器在半路**无声截断**（只拿到约一半字节），导致误判"服务器没响应"。务必回看 pcap **原始 seq 时序**确认到底是谁先发 FIN。
- **静默拒绝 ≠ 包错误**：服务器对缺授权的写操作是收包后直接 FIN、**不回错误帧**；别以为没报错就是包没问题。
- **登录限流**：短时间频繁登录会被断（只读探针也被断），和真问题缠在一起；靠离线验证减少登录，必要时等冷却。
- **符号命名**：demo 用裸名（`ADAUSDT`），实盘可能带后缀（`BTCUSD.c`）；取价/下单的 symbol 要用目标账户实际的名字。查不到就先列 symbols。
- **"读得出"≠"写得了"**：见第一步。

## 当前进度与下一个缺口

- #105 登录+只读、#106 下单 均已对齐上线（见记忆 `mt9-mt5-new-login-105`）。
- **2026-11-21 GTC demo 实测已通、无协议缺口**（mtapi main 01c9457 原样）：持仓改止损/止盈（设、改、清 TP=0，回读一致）、限价挂单、挂单改止损止盈、删挂单。它们与下单同走 type 108 + HMAC，#106 补齐后即通。
- **待验证**：部分平仓；其它券商/build。

## 证据与工具位置

具体密码学公式、帧偏移、关键函数地址、解密算法、工具命令见 **[references/protocol-facts.md](references/protocol-facts.md)**。活证据（Ghidra 工程、反编译、抓包、测试工具）在解协议那次会话的 scratchpad，路径记在记忆 `mt9-mt5-new-login-105`。
