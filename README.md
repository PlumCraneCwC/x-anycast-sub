# x-anycast-sub

给 **X 及其所属域名**做的 AdGuard Home 订阅：把受影响域名的 A 记录钉到一条当前能完成 TLS 握手的 anycast 边缘地址上，借一条能走通的路径。

- **X 主站、`twitter.com` 相关域名、`t.co`**：AAAA 返回 `NXDOMAIN`，只走 IPv4。
- **X 直播（`prod-fastly-p.video.pscp.tv`）**：同样只走 IPv4，**不能配置 IPv6**（原因见 [Fastly 媒体主机](#fastly-媒体主机)）。
- **Fastly 图片/视频媒体**：AAAA 默认也返回 `NXDOMAIN`；如果 `media-ips.txt` 上报了可用的 IPv6 边缘，会按主机固定到该 IPv6 边缘。当前 5 个 `twimg.com` 媒体主机已上报并启用 IPv6。

项目分两份订阅，对应两类主机：

- **`xcom.txt`**：托管在 Cloudflare 的主机，借 Cloudflare 边缘 IP 完成握手。
- **`xcom-media.txt`**：托管在 Fastly 的图片、视频媒体以及 X 直播播放主机，Fastly 的地址按可达性单独优选。

两边的思路一致：都走 anycast 边缘，都是「换一条能握手的路径」。区别只在地址从哪来，所以名字取 anycast，不限定在 Cloudflare。规则由 GitHub Actions 定时复验并发布到 GitHub Pages。

`xcom.txt` 覆盖 `x.com` 及其子域、`twitter.com` 与显式列出的 `www`/`mobile`/业务子域（`api`、`upload`、`syndication`、`help`、`analytics`、`business`、`developer`、`investor`）、`t.co` 短链。

> **前提：本订阅只解决 DNS 层。**
> 它不提供 TLS 分片、伪装或抗干扰能力。如果你的线路对该主机的 SNI 做了阻断，客户端必须**自备具备这些能力的工具**，否则仍然连不上。

## 订阅地址

```
https://PlumCraneCwC.github.io/x-anycast-sub/xcom.txt
https://PlumCraneCwC.github.io/x-anycast-sub/xcom-media.txt
```

第一条是 Cloudflare 主机，第二条是 Fastly 媒体主机，**两条都要加**。只加 `xcom.txt` 时，X 主站可能恢复，但图片、视频和直播仍会拿到原始 Fastly 解析结果，仍可能被分配到无法握手的边缘。两条都加在 AdGuard Home 的「过滤器 → DNS 阻止列表」里；添加后确认 `xcom-media.txt` 已成功加载并刷新规则。

另外注意两个设置：

- **更新间隔**建议改成 1 小时（默认 24 小时，规则会滞后）
- 本订阅只改写解析结果，不含 block 动作，不会拦截 HTTP 流量

## 它做什么

对 `targets.txt` 里的每个条目，输出两条规则：

```
||x.com^$dnstype=A,dnsrewrite=NOERROR;A;<边缘地址>
||x.com^$dnstype=AAAA,dnsrewrite=NXDOMAIN
```

- **A 重写**：把域名指向一条当前可与之完成 TLS 1.3 握手的边缘地址
- **AAAA 处理**：
  - `xcom.txt`：一律返回 `NXDOMAIN`
  - `xcom-media.txt` 的图片/视频主机：`media-ips.txt` 给了 IPv6 第三列时固定到该 IPv6 边缘，否则返回 `NXDOMAIN`
  - `prod-fastly-p.video.pscp.tv`：始终返回 `NXDOMAIN`，**不能用 IPv6**

**未列出的域名一律不改写。**

## 用了之后会怎样

前提是客户端已经具备 TLS 分片能力（见开头）。满足这一点时：

- X 的网页和 App 能正常打开，不再卡在 `403` 或 reload 页
- 时间线里的图片、视频从 `xcom-media.txt` 那条路径加载
- X 直播 HLS 走 `prod-fastly-p.video.pscp.tv`；它必须走 IPv4，不能借 IPv6
- **其它域名不受影响**：规则按域名精确匹配，既不按 IP 段拦，也不含任何 block 动作

只加了 `xcom.txt` 时，图片、视频和直播仍可能失败；统一下发后如果媒体仍异常，先确认 `xcom-media.txt` 是否真的加载并生效。

不满足前提时，DNS 这一层已经做对了，但 SNI 仍会在线路侧被切断——这时候问题不在订阅。

## 条目与通配

`targets.txt` 支持两种写法：

- `||x.com^` —— 通配，A 重写覆盖 `x.com` 及所有子域，新子域自动生效
- `api.x.com` —— 精确主机

但 **AAAA 的通配 `dnsrewrite` 不作用于子域**，所以像 `api.x.com` 这种被 App 单独使用的主机必须再显式列一遍，否则它的 AAAA 不会被屏蔽。

`twitter.com` 故意不用通配：`platform.twitter.com` 等媒体主机托管在 Fastly 上，通配改写会把它们一并指到 Cloudflare，握手会因证书不匹配失败。

## 地址从哪来

| 订阅 | 地址来源 | 刷新方式 |
| --- | --- | --- |
| `xcom.txt` | `static-ips.txt` | 路由器的 `/root/xcom-cf-optimize.sh` 手动运行后提交 |
| `xcom-media.txt` | 优先 `media-ips.txt`，失败时 `probe_media.py` 兜底 | 路由器 `/root/xcom-media-probe.sh` 每 30 分钟，加上 Actions 每 30 分钟 |

`xcom.txt` 的每个目标主机都必须在 `static-ips.txt` 里有地址；缺条目直接构建失败，不猜地址，也不发布未验证的规则。CI 发布时带 `--trust-static-pins`，直接采用 `static-ips.txt`；本地不带该参数时会对每个 pin 探测 3 次、至少 2 次通过才继续，否则中止。

`xcom-media.txt` 优先采用路由器上报的 `media-ips.txt`（上报地址优先生效）；只有某个主机上报的地址全部失败时，才退回 `probe_media.py` 自己的候选扫描。

这样分工的原因是：同一地址在几秒内连打几十次握手可能触发边缘限速；Cloudflare 的地址由国内线路实测后固定，CI 只负责发布前检查；Fastly 媒体则仍由 Actions 用上报清单复验并渲染。

## Fastly 媒体主机

`media-hosts.txt` 当前包含：

- **图片/视频/静态资源**：`pbs.twimg.com`、`abs.twimg.com`、`video.twimg.com`、`ton.twimg.com`、`cdn.syndication.twimg.com`
- **X 直播（HLS）**：`prod-fastly-p.video.pscp.tv`

这些主机 CNAME 到 `*.map.fastly.net`，不在 Cloudflare 上，借 CF 边缘没有用；Fastly 的地址集合里也混着一批永远无法完成握手的边缘。

### X 直播（HLS）

`prod-fastly-p.video.pscp.tv` 是 X 直播/广播实际使用的 Fastly 播放主机（`*.video.pscp.tv` 之一），实际请求形如 `https://prod-fastly-p.video.pscp.tv/Transcoding/v1/hls/...`。它的 A 记录当前由 `media-ips.txt` 固定到 `140.248.166.164`（2026-12-19 路由侧实测：证书匹配 `*.video.pscp.tv`，`/` 返回 400）。

直播地址可能随区域切换为 `prod-fastly-<region>.video.pscp.tv`。当前只验证并固定了 `prod-fastly-p`，订阅不会自动覆盖其他区域；遇到其他名字时，先实测，再把它加入 `media-hosts.txt` 与 `media-ips.txt`。

`video.twimg.com` 是点播、图片、短视频等媒体主机，不是直播 HLS 主机。

> **X 直播不能用 IPv6。** `prod-fastly-p.video.pscp.tv` 没有可用的 IPv6 边缘；Fastly 的 IPv6 边缘证书只覆盖 `*.twimg.com`，`*.video.pscp.tv` 不在证书 SAN 里，用这些地址会握手失败。它的 AAAA 必须保持 `NXDOMAIN`：不要给直播行加 IPv6 第三列，也不要直接对整个 `media-hosts.txt` 使用 `--aaaa-edge`。

### 探测与发布

`xcom-media.txt` 由两段配合生成：

1. **路由器侧** `/root/xcom-media-probe.sh`（cron `12,42 * * * *`，每 30 分钟）：对 6 个媒体主机逐一用 19 个 IPv4 候选和 5 个 IPv6 候选做真实握手；IPv4/IPv6 各自取最快的可用边缘，写入 `media-ips.txt` 并提交。任一主机失败就中止，保留上一版清单。IPv6 只在某个主机确实有可用边缘时才写入第三列；直播主机当前没有可用的 IPv6 边缘。
2. **Actions 侧** `.github/workflows/media.yml`（cron `7,37 * * * *`，每 30 分钟）：用 `probe_media.py --ips media-ips.txt` 读取上报清单，**上报地址优先生效**；某主机上报地址全部失败时，才回退到自己的候选扫描（Fastly 段 + 当前解析）。它只观察 GitHub runner 的网络：边缘本身不可达或证书不匹配会被筛掉，但国内线路的 SNI 阻断它看不出来，所以国内可达性由路由器侧和客户端分片负责。

两段都以「TLS 握手成功 + 可接受的 HTTP 状态行」为准；Fastly 对 `/` 返回 400 是正常的。`probe_media.py` 接受的响应状态见脚本中的 `ACCEPT_STATUS`；路由器脚本接受 2xx–5xx。

### 可选 IPv6

Fastly 的 IPv6 边缘在 `2a04:4e42::/32` 中。当前 2026-12-19 18:46 的路由侧上报里，5 个 `twimg.com` 媒体主机都已带 IPv6 边缘，`xcom-media.txt` 会为它们输出 AAAA 固定规则；`prod-fastly-p.video.pscp.tv` 没有 IPv6，AAAA 仍为 `NXDOMAIN`。

同一轮路由侧握手的耗时（只代表当时线路，波动较大）：IPv6 `0.585–0.663` 秒，IPv4 `0.667–0.716` 秒，直播 `prod-fastly-p` 的 IPv4 约 `1.066` 秒。

`media-ips.txt` 的格式是每行 `主机名 IPv4 [IPv6]`，第三列逐主机生效：

```
abs.twimg.com 151.101.160.158 2a04:4e42:a00::159
pbs.twimg.com 146.75.104.159 2a04:4e42:c00::159
```

- 第一行会输出 AAAA 固定到 `2a04:4e42:a00::159`，第二行同理
- 去掉某行的第三列，下一次生成时该主机 AAAA 会回到 `NXDOMAIN`
- **直播主机永远不要加第三列**；它没有可用的 Fastly IPv6 证书和边缘
- `probe_media.py` 另有 `--aaaa-edge` 参数，会把**所有**主机写成同一个 AAAA。当前 `media-hosts.txt` 包含直播主机，因此**不要在当前清单上使用该参数**；逐主机 IPv6 请用 `media-ips.txt` 第三列

### 明确不处理的主机

`abs-0.twimg.com`、`pbs-0.twimg.com`、`r.twimg.com`、`ma.twimg.com`、`g.twimg.com`、`twttr.com`、`tweetdeck.com`。它们在 Twitter 自有的 AS13414 里，整个自治域被封，改 DNS 没有意义。

## Cloudflare 入口怎么选

不盯着几个手挑的入口，而是把 Cloudflare 公布的 IPv4 段整体抽样。路由器上的 `/root/xcom-cf-optimize.sh` 负责这一步（当前手动运行，不是定时任务）：

1. 每次运行先检查本地缓存的 `https://www.cloudflare.com/ips-v4`；超过 24 小时就重新拉取。
2. 对每个已公布网段随机取 5 个 `/24`，再随机化最后一段；另加 5 个历史可用入口，约 80 个候选。
3. 16 路并发，用 `--resolve x.com:443:<IP>` 对每个候选发一次 `x.com` 的 TLS 握手加 HTTP 请求，4 秒超时，任何 2xx/3xx/4xx 都算通过。
4. 取最快的一个写入 `static-ips.txt`，14 个目标主机共用同一个入口；任一主机失败不会发布。

`x.com` 通就够——这些域名都走 Cloudflare，证书由它统一下发到全部边缘节点，一个入口能完成握手，`twitter.com`、`t.co` 通常也能用，所以不必逐个主机复测。

## Fastly 入口怎么选

思路和 Cloudflare 那节一样，但 Fastly 的地址分布有一个更省事的规律：**边缘地址落在每个 `/24` 的 `.159` 上**。

1. 从 Fastly 公布的 IPv4 段出发，每段按 `/24` 拆开，各取 `.159`，约 1200 个候选；另外每段再随机采 4 个地址作为补充。
2. 32 路并发（`WORKERS = 32`）对候选发一次真实域名的 TLS 握手加 HTTP 请求；某一批里出现可用的就取最快的一条，不再往下扫。每个候选地址只测一次（`ATTEMPTS = 1`）。
3. 有 `media-ips.txt` 上报地址时，先测上报地址，取最快的一条；每个主机单独测，取各自最快的可用地址。只有上报地址全部失败时才进入第 2 步的候选扫描。

不测下载速度——握手能成是这里的唯一门槛，快慢交给国内侧实测决定（见上文的 `media-ips.txt`）。

## `static-ips.txt`

`static-ips.txt` 是 `xcom.txt` 的固定地址表，每行 `主机名 地址`：

```
api.x.com <边缘地址>
t.co <边缘地址>
```

`xcom.txt` 只使用 `static-ips.txt` 里的地址，写入的条目不再做候选搜索。CI 发布时带 `--trust-static-pins`，直接采用这里的地址、不在 runner 上重复探测；本地不带该参数时才会逐条探测每个 pin（每地址 3 次、至少 2 次成功），收到合法 HTTP 状态行即算通过，边缘对 `/` 返回 400/403 属正常。

`static-ips.txt` 由路由器脚本重新生成并提交，**手工修改会被下一次运行覆盖**。

## 发布

1. 仓库默认分支 `main`
2. Settings → Pages → Source 选 **GitHub Actions**
3. Actions → `Refresh and publish affected X AdGuard rules` → Run workflow
4. 首次部署完成后订阅地址为 `https://<OWNER>.github.io/<REPO>/xcom.txt`

两个工作流：

- **`publish.yml`（`Refresh and publish affected X AdGuard rules`）**：每 3 小时运行一次（cron `23 */3 * * *`，UTC）；`workflow_dispatch`、`targets.txt`、`static-ips.txt`、`scripts/**`、`tests/**`、`site/**` 以及该工作流本身的变更也会触发。它跑单元测试、生成 `xcom.txt` 并部署 Pages。
- **`media.yml`（`Refresh the Fastly media edges`）**：每 30 分钟运行一次（cron `7,37 * * * *`）；`workflow_dispatch`、`media-hosts.txt`、`media-ips.txt`、`scripts/probe_media.py` 以及该工作流本身的变更也会触发。它用 `media-ips.txt` 生成 `site/xcom-media.txt`；有变化就提交，再触发一次 `publish.yml` 发布 Pages。失败时保留上一版，不会发布未验证的规则。

`README.md` 的改动不会触发发布。GitHub 高负载时定时任务可能延迟。

## 回滚

在 AdGuard Home 里停用或删除该订阅并刷新缓存即可。想停止自动更新可在 GitHub 停用 workflow；已部署的规则不会自动清除。想连订阅本身一起撤掉，直接删除这个仓库即可，Pages 会随之失效。

## 常见问题

**为什么不给 X 主站和 X 直播借 IPv6？**

- **X 直播**：`prod-fastly-p.video.pscp.tv` 没有可用 IPv6 边缘；Fastly 的 IPv6 地址证书只覆盖 `*.twimg.com`，没有 `*.video.pscp.tv`，写 AAAA 会握手失败。
- **X 主站 / Cloudflare**：Cloudflare 公布的 IPv6 段较少（当前 7 条，含 `/29`），可替换的入口远少于 IPv4；Fastly 的 IPv6 也集中在 `2a04:4e42::/32`。
- **线路差异**：家庭宽带、蜂窝网络、双栈隧道对 IPv6 的处置各不相同，同一份规则在不同客户端上表现可能完全相反。
- **限速**：部分运营商对 IPv6 流量单独限速。

Fastly 的 `twimg.com` 图片/视频媒体已经按主机启用了 IPv6（见 [可选 IPv6](#可选-ipv6)）；X 主站、`twitter.com`、`t.co` 和 X 直播保持 IPv4。

**为什么 AAAA 返 `NXDOMAIN`，而不是给一个假地址？**

对 X 主站、`twitter.com`、`t.co` 和 X 直播来说，返回不存在的 v6 地址会让客户端先尝试、等超时才回落 IPv4，App 启动就慢一拍；`NXDOMAIN` 让它当场放弃 v6。Fastly 的 `twimg.com` 媒体主机如果上报了可用 IPv6 边缘，则改为固定到该 IPv6 边缘（见 [可选 IPv6](#可选-ipv6)）。

**订阅加上了，X 还是打不开？**

先确认两条订阅都已加载并刷新，特别是 `xcom-media.txt`；如果只有网页正常而图片/视频/直播不正常，多半是 `xcom-media.txt` 没有生效或 AGH 还没刷新。再检查客户端是否真的开了 TLS 分片——没开的话，即使 DNS 已经指到可用边缘，SNI 仍可能被切断，换什么地址都没用。

**为什么不用代理或 VPN？**

> 因为这本来就是我闲来无聊折腾着玩的一个 **玩具项目**，没打算跟正经工具比。
>
> 它只做 DNS 这一层，剩下的交给客户端自己。

## 本地验证

```sh
python3 -m unittest discover -s tests -v
python3 scripts/build_filter.py --output /tmp/xcom.txt --trust-static-pins
python3 scripts/probe_media.py --ips media-ips.txt --output /tmp/xcom-media.txt
# 只验证 X 直播主机（会真实联网）：
python3 scripts/probe_media.py --ips media-ips.txt --only prod-fastly-p.video.pscp.tv --output /tmp/pscp.txt
```

说明：

- `build_filter.py --trust-static-pins` **不联网探测**，只校验目标完整性并渲染 `static-ips.txt` 中的固定地址；它不支持 `--only`。想让它真实复验 pin，去掉 `--trust-static-pins`（会对每个 pin 测 3 次、至少 2 次成功）；如果只想测少数主机，用 `--targets <子集文件>` 缩小目标，避免短时间批量握手触发限速。
- `probe_media.py` 才会真实出站探测，支持 `--only` 和 `--ips`，写指定输出文件；在含直播主机的清单上不要加 `--aaaa-edge`。
- `scripts/client_verify.py` 是旧的本地 Cloudflare 候选测量脚本（会写 `preferred-ip.txt`）；当前发布流程不使用它，`preferred-ip.txt` 也不参与构建。

## 目录

- `targets.txt` —— 要处理的 X 域名（通配或精确主机）
- `static-ips.txt` —— `xcom.txt` 的固定地址（由路由器脚本刷新）
- `media-hosts.txt` —— Fastly 媒体/直播主机清单
- `media-ips.txt` —— 国内实测可用的 Fastly 地址（含可选的 IPv6 第三列）
- `scripts/build_filter.py` —— 校验目标与固定地址并生成 `xcom.txt`
- `scripts/probe_media.py` —— 探测 Fastly 边缘并生成 `xcom-media.txt`
- `scripts/client_verify.py` —— 旧的本地 Cloudflare 候选测量脚本（当前发布流程不使用）
- `scripts/diagnose_hosts.py` —— 客户端侧诊断：哪些观察到的域名当前握手失败
- `tests/` —— 单元测试
- `site/` —— GitHub Pages 产物（`xcom-media.txt` 会由工作流更新）
- `.github/workflows/` —— 发布与媒体刷新工作流
