# MT5 协议事实（已坐实）

坐实于 2026-11-21，GTC（GTCGlobalSA / GTCGlobalTrade）build 6230/6290，官方 iOS 6290 客户端逆向 + 抓包双向坐实。偏移/地址对该 build 成立，升 build 需重验。

## 帧格式

- 每帧：`[type:1][len:4 LE][pid:2 LE][flg:2 LE][payload: len 字节]`。
- `flg`：2=普通，3=压缩（payload = `[uncompLen:4][compLen:4][raw-deflate]`，裸 deflate 无 zlib 头，首字节常见 `03`）。
- 常见 type：`0x00`=握手/hello，`0xFB`(251)=新登录请求/应答，`0xFC`(252)=新登录授权，`0x0C`(12)=RequestTradeInfo/账户装载，`0x69`(105)=订阅/tick，`0x65`(101)=挂单/历史请求，`0x6C`(108)=下单请求 & 下单结果，`0x37`(55)=成交/交易事务，`0x33`(51)=品种数据，`0x0A`(10)=ping，`0x32`(50)=报价。

## 新登录协议（0xFB/0xFC，build ≥ ~5916）

服务器对旧 build 5400 登录回 `OLD_VERSION` 或状态 `1035`；此时重连、宣称 build 6290 走新流程：

```
C: type 0 (34B，宣称新 build)          → S: type 0 status=1035
C: 0xFB (128B，请求 seed)              → S: 0xFB status=0，payload+0x0e 起 16B = seed
C: 0xFC (268B，口令证明+第二道证明)      → S: 0xFC 授权应答
之后 RequestTradeInfo(type 12) 起与旧流程同构
```

登录阶段所有帧用**固定 CryptKey 的 EasyCrypt**；服务器 0xFC 之后用会话流密钥。

### 客户端 0xFC（268B）—— 两道证明（关键）

官方构造函数：`FUN_100111c28`（收到 0xFB 后构造并发 0xFC）→ 第二证明算在 `FUN_100114a70`，innerKey 在 `FUN_100116a50`。官方先 `_arc4random_buf` 把 268B 填满随机，再只覆写下面两处，其余随机、服务器不校验：

| 偏移 | 长度 | 内容 | 服务器用途 |
|---|---|---|---|
| 0x00 | 8 | 随机 | 不校验 |
| 0x08 | 16 | MD5 口令证明 | **只读**授权 |
| 0x18 | 32 | `SHA256(innerKey ‖ seed)` | **交易**授权 |

- `innerKey = SHA256( login_u64_LE ‖ pwd_utf16le ‖ "MQ"_utf16le )`
- `seed` = 服务器 0xFB 应答 payload 偏移 0x0e 起 16B
- MD5 口令证明 = MD5 状态续接：先 `MD5(login_u64_LE ‖ pwd_utf16le ‖ "MQ"_utf16le)` 收尾，再喂 seed 收尾（旧密码包同公式）。
- **缺 0x18 这 32B → 只读可授权，但下单被服务器静默拒绝（收包不回成交、随即 FIN）。** 这是 #106 的根因。

### 服务器 0xFC 应答固定结构偏移

| 偏移 | 内容 |
|---|---|
| 0x08 | status（Msg.DONE=成功）|
| 0x2c / 0x2e | TradeBuild / SymBuild (int16) |
| 0x60, +0x80 | 服务器名（utf16）|
| 0x1e0, +0x100 | **会话流密钥**（256B，直接当 cipher key 用）|
| 0x314, +0x80 | **ProtectKey 派生用 blob**（128B，每次登录随机）|
| 0x3d4 起 | TLV（tag u8 + len u32）：tag 1=券商证书，tag 28=LoginId |

## 会话流加密（0xFC 之后双向）

cipher-feedback，加解密各一条连续流（跨帧不重置 index/prev），只覆盖 payload（9B 帧头明文）：

```
# 加密：cipher[i] = plain[i] ^ ((prev_plain + key[idx % len(key)]) & 0xff); prev_plain = plain[i]; idx++
# 解密：plain[i]  = cipher[i] ^ ((prev_plain + key[idx % len(key)]) & 0xff); prev_plain = plain[i]; idx++
# key = 服务器 0xFC[0x1e0:0x1e0+256]
```

mtapi 对应：`PackEncrypt.EncryptPacket` / `PackDecrypt`。index 从 0xFC 之后第一帧起算，服务器须解出同样字节流才同步；任何一帧长度对不上就全乱。

## 下单（type 0x6C / 108，SendCompress + HMAC）

- 包体（解压后）：`[mode:1][UDT.GetBytes(req)][tag 0x55][len:4 LE][HMAC:32]`。
- 签名：`HMAC-SHA256( ProtectKey, UDT.GetBytes(req) )`，附 tag `0x55` + len32(=32) + 32B MAC。
- 市价单 Price 字段填 0（mtapi 曾误填市价@struct 0x210 被拒）。
- 官方签名函数 `FUN_10006d3b8`；专用 MT5 HMAC 在 `FUN_10036ffc8`（靠 0x36363636/0x5c5c5c5c 常量找到）。

### ProtectKey 本地派生（新协议不下发 tag 27）

```
innerKey   = SHA256( login_u64_LE ‖ pwd_utf16le ‖ "MQ"_utf16le )
serverBlob = 服务器 0xFC[0x314 : 0x314+128]            # 每次登录随机
decoded    = Crypt.Decode( serverBlob, innerKey )       # 见下
ProtectKey = SHA256( decoded ‖ innerKey )
```

与旧 `GetProtectKey` 同构，只是 md5→sha256、tag27→固定偏移 blob。关键函数：派生 `FUN_100116278`（innerKey `FUN_100116a50` / Decode `FUN_1002fd5a8` / SHA256 `FUN_10036fda0`），setProtectKey `FUN_10006d2b8`。

### Crypt.Decode（cipher-feedback，与会话流同形不同 key）

```
out[i] = buf[i] ^ ((key[i % len(key)] + prev_cipher) & 0xff); prev_cipher = buf[i]
```

## 离线验证片段（python）

```python
import hashlib, hmac, struct
def inner_key(login, pwd):
    return hashlib.sha256(struct.pack('<Q', login) + pwd.encode('utf-16-le') + "MQ".encode('utf-16-le')).digest()
def proof2(login, pwd, seed):                      # 0xFC[0x18]
    return hashlib.sha256(inner_key(login, pwd) + seed).digest()
def decode(buf, key):                              # Crypt.Decode
    out, prev = bytearray(), 0
    for i, c in enumerate(buf):
        out.append(c ^ ((key[i % len(key)] + prev) & 0xff)); prev = c
    return bytes(out)
def protect_key(login, pwd, server_blob):          # server_blob = fc[0x314:0x314+128]
    ik = inner_key(login, pwd)
    return hashlib.sha256(decode(server_blob, ik) + ik).digest()
def trade_mac(pk, req):                            # req = UDT.GetBytes(req)（0x55 tag 之前的净请求）
    return hmac.new(pk, req, hashlib.sha256).digest()
```

验证法：`proof2(...) == 官方抓包 0xFC[0x18:0x38]`；`trade_mac(protect_key(...), 官方净请求) == 官方包尾 32B MAC`。两者都匹配即公式正确、服务器会接受。

## 工具命令

```bash
# Ghidra headless 反编译（自带 JDK + 自编 mac_arm_64 反编译器，在解协议会话的 scratchpad）
export JAVA_HOME=<scratchpad>/jdk/jdk-21.*/Contents/Home
export GHIDRA_INSTALL_DIR=<scratchpad>/ghidra/ghidra_12.1.4_PUBLIC
export DECOMP_OUT=decomp ADDRS=100111c28,100114a70     # 逗号分隔地址
"$GHIDRA_INSTALL_DIR/support/analyzeHeadless" gproj mt5 -process mt5bin -noanalysis \
  -scriptPath gscripts -postScript decomp_at.java

# lldb hook 官方 App（模拟器）
#   simctl launch --wait-for-debugger <udid> <bundle>；attach；
#   BreakpointCreateBySBAddress(target.ResolveFileAddress(fileaddr))

# 确定性构建 mt5api.dll（拿 pin 哈希）
BD=$(mktemp -d)/s; mkdir -p "$BD"
(cd <mtapi-repo> && git archive <commit> csharp-optimized/mt5api) | tar -x -C "$BD"
REAL=$(cd "$BD" && pwd -P)
(cd "$REAL/csharp-optimized/mt5api" && dotnet build -c Release -p:PathMap="$REAL/=/_/" mt5api.csproj)
shasum -a 256 "$REAL/csharp-optimized/mt5api/bin/Release/netstandard2.0/mt5api.dll"
```

## 已知接入点 / 账户（服务器地址非机密；密码不入此文）

- GTC demo：`GTCGlobalTrade-Demo` = `192.109.15.54:443`，demo 可自由下单。
- GTC 实盘：`GTCGlobalSA-Server 3` = `39.105.131.85:443`（从实盘登录 pcap 认出：承载完整会话 ~500KB 的那个 IP；其余接入 IP 只回 ~100B 探测）。实盘**只读**，严禁写。
- 本机直连券商 IP 常不通，走系统代理 `127.0.0.1:7899`（转发器 `fwd.py`）。
