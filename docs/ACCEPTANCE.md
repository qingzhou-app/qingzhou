# 轻舟 — 待验收清单 / Acceptance Checklist

## 2026-10-29 build37：无节点直连与会话/日度流量

- 直连启动不再要求节点，不生成代理出口，也不探测“节点出口 IP”；规则/全局仍需节点。无节点时不能把运行中的直连切成代理模式，保持原模式并提示。仅选择未来代理节点不重启直连隧道。
- 首页及连接页统一入口“域名流量分析”，周期为“本次 / 日度 / 月度”，默认本次、全部路由。会话以 VPN 隧道生命周期为准；主 App 重开不清零，隧道全量重启新开一轮，原地换节点/调整定时不清零。关闭后可查看最近一次会话；新会话未采样时不显示旧会话数字。
- 日度保留31天，月度保留6个月；每周期512主域名及未知/其他桶。旧月账和去重基线兼容，不回填历史每日字节，不加入云同步。
- 新增10项测试（原实现失败证据已记录），最终全量1070项：1069通过、1项缺历史真实回放输入跳过、0失败。包含真实libXray无节点直连配置预检、跨日增量、会话重启、序列化去重、旧账本兼容和直连IP归属。
- iOS/macOS最终产物签名构建及严格签名校验通过。Mac已覆盖安装build37，旧包备份至`/private/tmp/qingzhou-before-build37.app`，尚未重新启动主App。iPhone安装被锁屏阻止（CoreDevice 12040/10003：无法挂载开发镜像），已请求解锁，尚未安装。桌面CUA仍报native pipe startup failed，不能把编译/内核预检算成真机开关与页面交互通过。
- 待真机：无节点直连启停/网页、代理与直连切换、本次会话新增/清零/重开App保持、三周期筛选搜索、系统Widget与实际连接一致。

证据：`/private/tmp/qz-session-red.log`、`qz-direct-ip-red.log`、`qz-direct-mode-red.log`、`qz-build37-tests-final.log`、`qz-build37-{ios,mac}-final.log`。

## 2026-10-27 19时后系统功能继续验收

- **切网恢复通过**：`system-settled.xcresult` 中 `testWiFiCellularRoundTrip` 完整通过（51.400秒）。系统设置实际关闭Wi-Fi、蜂窝阶段VPN与两路不同IP通过；重新开启Wi-Fi并等待网络勾选标记，回App刷新后VPN与两路不同IP再次通过。最后Wi-Fi保持开启并已入网。此用例重开主App读取状态，证明切网后恢复可用，**不证明已有下载/通话零中断**。
- 首轮恢复点击在跨App激活时未生效，独立`restore-wifi.xcresult`已恢复并验证入网及公网IP。验收脚本改为重新打开系统设置，并将异常清理移到XCTest `tearDown`，避免只依赖Swift `defer`。
- **系统显示证据**：真实灵动岛出现轻舟连接图标与计时；通知中心有实时活动卡片；用户锁屏区域已有矩形及圆形轻舟Widget，矩形显示已连接。未添加/移动用户桌面组件，截图只保留本机。
- **停止状态通过、快速重连尚有问题**：`system-lifecycle.xcresult`实测关闭VPN后矩形Widget变为未连接、实时活动消失；重新连接后实时活动恢复，但矩形Widget在20秒内仍显示未连接。该场景未通过，不以App首页已连接替代Widget状态。
- 后续对照`system-settled.xcresult`中，重连后留在前台完成网络探测再进通知中心，Widget和实时活动均显示已连接；但该生命周期用例有初始实时活动未等待创建、IP分次读取遇到界面刷新竞态两处失败，不能把整个结果包标为通过。IP读取改为一次AX快照，实时活动启动改为有界等待，继续复验。快速退出前台的刷新问题保留独立待修复，尚未断言系统节流或应用轮询是唯一根因。
- **正常连接生命周期通过**：`control-lifecycle.xcresult`中的生命周期用例通过（58.994秒），包括初始Widget/实时活动显示、停止后Widget未连接与活动消失、重新连接且网络探测成功后两者恢复。快速退后台场景单独保留`testQuickBackgroundWidgetAfterReconnect`回归，不被正常流程通过覆盖。
- **控制中心启停通过**：控件库搜索找到轻舟VPN，临时添加一项后执行`testTemporaryControlToggleAndRemove`（48.947秒、0失败，`control-toggle.xcresult`）。控件关闭→App确认VPN未连接；控件开启→显示已连接；随后删除本次新增控件，断言其已不存在，回App确认VPN已连接且两路有效IP不同。未操作系统通用VPN按钮，未移动其他控件。
- 一次性观察/添加/删除控件代码已从日常验收类移除，保存在本机证据目录`exploration-tests.swift`；保留页面、切网、正常系统生命周期和快速退出缺陷回归。系统截图含私人信息，仅本机保存。本轮产品build36未改动，不将验收脚本修正称为产品修复。

当前剩余边界：Mac状态栏路径仍需用户实际点击反馈（CUA会重新激活窗口，无法证明该入口）；快速退后台Widget显示问题、两条失败节点均为已测试但未通过；真实跨月/长期耗电、最低系统/小屏、已有长连接无中断、隔离环境的多设备云恢复及故障注入仍不宣称通过。没有把“正常流程通过”扩大为这些场景也通过。

证据目录仍为 `/private/tmp/qingzhou-build36-ui-acceptance/`。`testObserveSystemSurfaces`仅为观察采集，不计功能通过；锁屏/通知中心附件可能有私人通知，不提交版本库。

## 2026-10-27 晚间补验：手动 iCloud 与问题节点

- iPhone 14 Pro build36、真实用户数据、USB。新增独立验收用例进入设置，打开“立即恢复 iCloud 数据”，等待“云端当前版本”实际出现后截图，再取消、确认版本页消失并回首页。首轮打开/取消通过；补强列表加载断言后再次通过（30.827秒）。未选择任何恢复版本，未覆盖配置；普通启动没有自动恢复提醒。
- 两个问题节点再次定向诊断：第一条 TCP timeout、代理 probeFailed；第二条 TCP connected（409ms）、代理 probeFailed；两者备用目标均未完成。**仍未通过代理可用性验收**，未将错误归因于服务商、凭据或特定协议实现。没有切换用户当前选择节点。
- 诊断初始IP刷新两路均成功且不同；诊断结束时两路结果均空、失败标记亦均false，不能当作双路径通过或失败，随后用普通启动的独立首页UI刷新复验。
- 18:48组合复跑：iCloud列表加载/取消通过30.827秒，月度交互通过32.182秒；公网IP测试误把纯数字规则数`2209`识别为IPv4简写，出现3个地址的断言失败。失败界面树实际有一个点分IPv4和一个IPv6；已收紧测试查询格式，排除纯数字，不能把该轮报为全通过，也不能据此认定产品显示了第三个IP。
- 18:49严格格式独立复跑公网IP通过（18.101秒、1测试0失败、`TEST EXECUTE SUCCEEDED`，`strict-ip.xcresult`），刷新结束显示两路有效且不同的地址。三项分别取得通过证据；未声称之前的组合结果包全绿。本轮未改产品代码，未再出现code74；Mac收尾VPN为Connected。
- Mac CUA 可读取首页，但关闭窗口后查询界面会重新激活窗口；SystemUIServer入口超时、键盘状态栏入口未获得可操作菜单。故状态栏路径仍未验收，已请用户补一次关闭→状态栏“打开主窗口”的真实结果。不能把工具重新打开窗口算作该入口通过。
- Widget/Live Activity完整系统状态、完整切网、真实跨月、长期耗电与最低系统仍保留；本轮没有模拟或伪造这些结果。

本机证据：`/private/tmp/qingzhou-build36-ui-acceptance/cloud-manual.xcresult`、`evening-full.xcresult`、`nodes-evening.json`。截图和界面树仅保留本机，不提交版本库。

## 2026-10-27 18:35 code 74 定位与 Mac 开发服务恢复

- 同步采集 Mac CoreDevice/remoted 与手机 testmanagerd/Runner 日志：初始设备服务连接成功，失败发生在 IDE 向测试进程移交序列化通道后；手机报告 `Results channel was never configured`，随后 `Exiting due to IDE disconnection`。runner74 是该测试基础设施退出结果，不是轻舟业务错误码，也不是签名安装失败。
- 核对进程身份后，仅终止当前用户的 Mac CoreDeviceService（旧 PID3803）；系统重新创建 PID4612，设备仍 wired/paired/connected。未终止 root 服务，未改 VPN 路由、节点、系统代理或安全设置。
- Mac VPN 保持开启，下一轮两个测试方法均实际进入 App，越过此前启动握手失败点。该轮仍因月度页面点击后未打开、公网 IP 全界面逐标签读取超时而断言失败；**恢复执行不等于 UI 用例通过**。界面树包含两路不同的有效 IP。测试侧收窄 IP 查询并调整点击方式，继续重复验证。
- 当前结论为 Mac 侧开发会话异常、重建服务后恢复执行的证据；Apple 内部导致会话异常的深层原因尚未证明。前面的 VPN 关闭对照不能认定唯一根因。

本机证据：`/private/tmp/qingzhou-build36-ui-acceptance/phone-test-channel.log`、`mac-test-channel.log`、`recreated-coredevice.xcresult`。原始界面树和截图仅保留本机。

### 18:40 复测结论：两条完整真机 UI 用例通过

Mac VPN 全程 Connected，未再次重启 CoreDeviceService。修正测试侧点击方式（按已定位元素中心点击）和 IP 标签查询范围后，`coredevice-repeat.xcresult` 返回 `TEST EXECUTE SUCCEEDED`、退出0：

- 月度流量：打开、默认代理、直连/全部/代理切换、完整关键词搜索、无匹配提示、搜索前后总流量不变、清空搜索、完成返回，整条通过（31.566秒）。使用设备已有真实账本。
- 公网 IP：刷新后两路有效 IPv4/IPv6 地址成功显示、地址不同、无查询失败提示，整条通过。未将其中一路硬编码为 IPv4。
- 两次连续启动均已越过此前 code74 阶段，第二轮两条用例完整结束。当前阻塞已解除；可复现的恢复操作是重建 Mac 当前用户的 CoreDevice 服务。未据此声称 Apple 内部缺陷根因已完全确定，也不保证以后不会复发。
- 产品 build36 未改动，本轮仅调整独立验收脚本。iCloud启动提示检查也通过；手动恢复流程及其他系统级待验收项仍单独保留。

## 2026-10-27 18:10 Mac VPN 有界对照：测试通道进入用例

- 用户明确授权短暂断开 Mac 轻舟 VPN、约30秒后恢复。先启动恢复保障脚本，再经 App 正常开关停止；确认 Disconnected 后启动相同已签名的 iPhone XCUITest。27.00秒后请求恢复，脚本及 Mac UI 均确认 Connected，实际与选择节点一致。未延长停用时间，未修改节点或路由设置。
- **关闭 Mac VPN 时一次成功进入用例（后续未稳定复现）**：此前开启时均在测试方法前退出；本次关闭后进入 `testMonthlyTrafficRoutesSearchAndDismiss`，成功启动轻舟、读取首页、滑动、点击“月度域名流量”。恢复 Mac VPN 后测试通道立即断开，退出65/runner74。本次测试方法已开始，但完整用例未结束，不能记为用例通过；后续关闭状态仍失败，不能据单次对照认定唯一根因。
- **月度页面打开与真实数据呈现通过**：18:15通过设备截图独立确认手机停留在月度域名流量页，月份2026-10、代理范围选中，总量/上传/下载/排行/搜索框/完成按钮可见。筛选切换、搜索及关闭仍待执行。页面目前记录的代理流量1.41 GB，首项约占72.8%；这是已采集范围，不代表补回完整自然月。原图保留本机，不写入版本库。
- 进一步只读检查：CoreDevice IPv6 peer 在独立utun6上，Mac VPN默认IPv6路由在utun7；当前隧道access log中未找到该peer、CoreDevice域名或link-local目标，**尚未确定具体受影响的数据路径**。源码没有显式启用 includeAllNetworks/enforceRoutes。不能据此盲目放开所有局域网或修改系统路由；Apple TN3158仅作为设备通信受VPN影响的背景，非此项目具体根因证明。
- 手机截图仍显示5G；用户此前为排查关闭了Wi-Fi。两路IP的蜂窝运行验收见下节。完整两条交互用例需要比本次30秒更长的窗口，未擅自再次断开 Mac VPN。

本机证据：`/private/tmp/qingzhou-build36-ui-acceptance/approved-mac-off-control.json`、`approved-mac-off.log`、`approved-mac-off-at-restore.log`、`approved-mac-off.xcresult`、`after-approved-comparison.png`。Apple参考：https://developer.apple.com/documentation/technotes/tn3158-resolving-xcode-15-device-connection-issues 。

### 18:19 后续对照修正

用户另行允许最多3分钟停用。测试在 Mac VPN 断开状态下仍未进入用例，runner74；21.65秒即请求恢复，确认 Connected。失败后手机仍 wired、无密码锁定。此前“Mac VPN确实影响通道”的口头结论过强，已告知用户修正：目前是一次成功启动与多次失败，尚不能确认唯一根因或稳定恢复条件。旧 testmanagerd PID12076一直未变；本轮使用SIGKILL后独立进程查询确认它已退出，随后保持 Mac VPN 连接验证新测试会话。

- 新测试服务、Mac VPN开启时仍runner74；在本轮剩余预算内，再做“Mac VPN断开后终止并重新创建手机testmanagerd”的组合对照，22.38秒后同样失败并恢复。两轮测试停用合计约44秒，没有用满3分钟，0条完整UI用例通过。证据 `three-minute-control.json`、`three-minute.xcresult`、`fresh-off-control.json`、`fresh-off.xcresult`、`new-testmanager.xcresult`。
- 收尾通过App正常停止/启动恢复连接流程（stop会关闭On-Demand，不能只把CLI启动的Connected等同于完整恢复）；预先设置20秒自动恢复保护，实际正常App重连成功，保护脚本未触发兜底。最后UI显示Connected、实际节点与选择一致、公网IP双路径均有数据，CLI状态亦Connected。含收尾的累计停用仍小于本轮3分钟授权，未再启动测试。
- 收尾时短暂出现本机7897系统代理提示，后续只读查询无HTTP/SOCKS启用字段、无该端口监听，提示也消失；仅记录瞬时现象，未调整其他代理，也不能据此确定根因。停止重复试验，保留测试通道故障与完整UI验收待办；不为消除code74盲改VPN路由或放宽安全策略。

## 2026-10-27 下午 USB 真机复验

**已通过：VPN 停止/恢复、恢复后的节点一致性、关闭 Wi-Fi 后的公网 IP 双路径运行、静默启动、月度账本继续累计。UI 自动化仍未进入测试方法，不能标页面通过。**

- 用户接好 iPhone 14 Pro，CoreDevice 确认 `wired / paired / connected`、手机无密码锁定。用户随后在设置关闭 Wi-Fi 并确认 UI 自动化已开启；纯 USB 重跑仍在进入用例前 `code 74 / IDE disconnection`，0 条完成。开发镜像 `27A266a` 检查兼容且可用，未出现签名安装失败。
- 手机 VPN 对照：17:35 停止后取得16个状态样本，终态 disconnected，进程列表无轻舟 Tunnel；此条件下 XCTest 仍失败。17:36 恢复，终态 connected、实际节点与选择一致。不能据这次通道失败归因轻舟节点或手机隧道。
- 17:46 仅重开主 App 后重新记录16次状态，后14次 connected 且节点匹配，自动恢复提示0次。两路 IP 均新鲜获取、无失败、出口不同（完成于17:46:24）；当时用户已关闭 Wi-Fi。与17:36恢复轮相比，代理账本新增7,530字节、直连新增7,016,402字节；这段增量涵盖期间后台活动，不归因为测试请求用量，也不等于完整切网无中断验收。
- 测试服务收到 SIGTERM，但后续仍显示同一 PID，未将该操作认定为服务已重启。Mac 侧 `scutil --nc stop` 未能取得稳定断开状态，脚本未启动对照测试并确认最后 Connected；不能据此排除 Mac VPN 的影响。尝试正常 UI 停止时自动审批要求本轮明确确认，已另行询问，当前保留连接。
- 新增独立验收驱动覆盖公网 IP 刷新、月度页面切换/搜索/关闭；断言同时识别 IPv4/IPv6、要求完整搜索词和真实字节值，避免只凭标签或部分输入误报。`TEST BUILD SUCCEEDED`；控件定位仍待真机执行确认，暂不宣称这两条 UI 用例可通过。

本机证据：`/private/tmp/qingzhou-build36-ui-acceptance/`。结果包 `wired.xcresult`、`vpn-off.xcresult`、`usb-only.xcresult`；有效运行记录 `vpn-stopped-state.json`、`restore-state.json`、`cellular-state.json`、`cellular-network.json`。17:36首次启动的网络记录未完成配置采认、没有 IP，不作为双路径失败或通过证据。

## 2026-10-27 直接真机 UI 验收准备（用户要求暂停至次日）

- 用户明确跳过镜像，改用直接真机验收。新增独立 XcodeGen 验收工程 `Apps/DeviceAcceptance/project.yml`，面向已安装的轻舟 App，不依赖或重新安装主 App；没有启用示例数据、恢复云配置或修改节点。
- XCUITest 驱动签名编译和 iPhone 安装成功，但 02:34 在测试方法执行前退出：`code 74`、`IDE disconnection`、`XCTestDriverInterface:XCTestManager_IDEInterface` 通道请求被拒绝。**0 条 UI 用例完成，不能将此轮计为页面通过，也不能据此判定轻舟功能失败。** 新增测试的控件定位及断言仍需实际运行验证。
- CoreDevice 查询确认已配对、Developer Mode 已开启、连接为 `localNetwork`，锁定状态 `passcodeRequired=false`。保留本机日志和结果包 `/private/tmp/qingzhou-build36-ui-acceptance/first.xcresult`；诊断未对外发送。
- 已请求改用支持数据传输的 USB 线。用户随后要求等明天，停止继续测试。下次先确认 USB 设备连接，再运行月度流量筛选/搜索/关闭、公网 IP 双路径刷新；原有已通过运行验收结论保持，未完成条目继续保留。

## 2026-10-27 build36 iPhone 14 Pro解锁后运行验收

### 工具恢复补记（02:16后）

- 用户要求继续解决工具阻塞。使用客户端自带CLI的`app-server daemon restart`，官方流程等待60秒后退出旧PID1667，创建新PID98652，返回`status=restarted`。后台版本仍0.164.0，没有更换包、修改安全策略或绕过身份验证。
- 重启后CUA成功取得iPhone镜像画面，轻舟首页VPN已连接，rule模式、当前实际节点与选择一致。证明此前native pipe身份校验阻塞已恢复；仅重启桌面窗口没有达到同样效果。
- 镜像滚动/坐标点击仍报`noWindowsAvailable`，窗口Raise及键盘翻页未解决；通过正常⌘Q重开镜像后用户自行完成Mac密码验证，未收集密码。解锁后坐标点击/滚动仍失败，明确保留月度详情UI及Widget等依赖点击项目。
- 键盘逐步确认焦点可完成Safari导航：02:23实际加载`https://example.com`正文，随后打开MDN公开`flower.mp4`，观察到视频花朵画面变化，02:24退出播放器返回原网页。**基础网页访问与短MP4播放通过**；没有据此宣称YouTube、长视频、音频或Wi-Fi↔蜂窝已通过。当前规则模式，不单凭网页画面推断该站实际分流出口。
- 连续发送快捷键/文本时焦点尚未稳定会产生错序；粘贴也未可靠同步。本轮改为每步观察焦点后再输入，核对正确地址再提交。错误输入轮不计通过；Safari搜索建议可能留有该轮文本。结束时⌘W关闭了镜像窗口（工具报App quit），没有确认Safari测试标签已关闭。VPN未主动切换或停用。
- 本机恢复日志：`/private/tmp/qz-daemon-restart.log`。未触碰轻舟配置和VPN连接。


**结论：手机公网IP双路径运行通过；节点可用性部分通过；月度采集继续增长。页面交互未验收。**

- 独立应用数据库确认1.0(36)。首次launch仅激活已有进程，读取到的34旧验收文件明确排除；仅SIGTERM已核对主App后普通启动，产生36新时间戳记录。
- 公网IP：01:56:19、01:59:03、02:00:51三轮结束记录中，direct/proxy均成功、IP不同、VPN running=true；配置ID保持一致。记录仅布尔/时间，不导出实际IP。补齐此前手机Locked导致的运行空缺，不等同于首页布局验收。
- 普通启动及后续重开各16次采样，无云恢复确认或版本列表；稳定样本实际节点/选择及rule模式匹配。隧道PID11742在主App重启前后保持，连接起点01:54:01不变。
- 手机列表为33个Trojan，与Mac34节点清单不同，结果分开统计。整轮TCP32成功/1超时，代理31成功/2失败；两个失败节点再次复测结果一致。一条TCP超时且代理失败，另一条TCP约339ms但代理失败；第二目标均未完成，仅辅助证据。没有修改节点凭据或声称已定位服务商根因。
- 月度账本：01:56:27样本代理1,440,292,843/直连649,103,851字节；01:57:42样本代理1,440,336,957/直连649,235,265字节，分别新增44,114/131,414字节，账本更新时间推进，配置身份未变。未将这些增量视为服务商账单，也未据此声称视频/页面已通过。
- 镜像授权已补齐：用户明确“确认允许本轮使用 iPhone 镜像继续交互验收”，此前审批限制不再作为待办。实际调用与重建CUA会话后重试均报`Sky Computer Use native pipe startup failed`，未取得画面或执行页面交互。用户重启桌面客户端后仍失败；系统日志显示服务已启动、IPC存在，但50次报`Sender process is not authenticated`。服务安装版与内置版版本/二进制一致，客户端及服务严格签名校验通过；再次重建CUA仍失败，内部身份验证失败的深层原因未确定。当前阻塞为自动化客户端身份校验，不是新的用户授权缺失。网页/视频、月度详情UI、Wi-Fi↔蜂窝及Widget系统交互保留待验收，不重复请求同一授权。精简诊断：`/private/tmp/qz-computer-use-blocker.txt`。
- 收尾保持本轮初始已开启的VPN、原选择和配置，诊断任务已完成；未执行云恢复、未发布内容、未新增代码或重复运行无关测试。

时间为北京时间。证据位于`/private/tmp/qingzhou-build35-acceptance/`：`ios36-current-apps.json`、`ios36-fresh-state.json`、`ios36-fresh-network.json`、`ios36-nodes-final.json`、`ios36-nodes-state.json`、`ios36-nodes-processes.json`、`ios36-recheck-final.json`。旧34文件`ios36-unlocked-initial.json`仅用于说明排除了陈旧证据，不计为本轮通过。


## 2026-10-27 build36 逐项验收结论（按晚间复验更新）

| 优先级 / 项目 | 本轮结论 | 仍需补齐 |
|---|---|---|
| P0 公网IP | **Mac通过**：首页曾实际显示物理直连中国北京与节点出口荷兰阿姆斯特丹；最终36运行记录再次确认两路均成功、IP不同、VPN运行、配置回执有效。 | iPhone运行与首页刷新、两路不同地址的UI用例已通过。 |
| P1 TCP测速 | **Mac通过**：最终生产探针31/31 TCP节点成功，含两条IPv6-only；3个Hysteria2使用UDP，不纳入TCP失败。 | iPhone整轮32/33 TCP成功；晚间两条问题节点复查分别超时和409ms，不能把代理失败等同TCP失败。 |
| P1 代理可用性 | **部分通过**：首轮32个代理请求成功，复测补齐1个，共33/34有成功证据；剩余1个重复TCP成功、默认代理目标失败。 | 该节点第二目标也未完成，仅作辅助线索，不据此断言凭据、出口或服务端根因。 |
| P1 Mac状态栏恢复 | **未验收**：唯一主窗口/openWindow修复已存在并通过构建。 | CUA已可读主窗口，但读窗口会重新激活App、系统状态栏入口不可用，不能替代关闭后点击状态栏的真实测试。 |
| P1 手机网页/视频、切网、月度详情 | **部分通过**：build36基础网页/短视频、真实月度页面的筛选/搜索/关闭已通过。 | Wi-Fi→蜂窝→Wi-Fi恢复可用已通过；现有长连接零中断和长视频仍待验收。 |
| P2 Widget / Live Activity | **正常连接→停止→重连系统生命周期通过；快速退后台的Widget刷新未通过**。 | 快速重连显示延迟、异常/无响应场景；控制中心专项结果见最新补记。 |
| P2 多设备云冲突 / 历史恢复 | **工程回归通过、手动版本列表加载和取消通过、真实恢复未验收**。 | 隔离测试数据和可操作的两端；未覆盖或恢复用户私有配置。 |
| P2 跨月 / 耗电 / 兼容性 | **保留待验收**。账本边界回归通过。 | 真实跨月与长时间观测；最低系统、小屏、动态字体实际环境。 |

### TCP修复和验证范围

- 相同节点/同一物理接口对照：Network.framework默认代理选择时ENETDOWN，`preferNoProxies=true`时握手成功。探针现在同时绑定物理接口与显式忽略代理，不修改系统代理设置。
- 另两条节点只有AAAA记录；旧A-only查询误报DNS失败。现在A先启动，最多200ms后启动AAAA，两种地址族共享总时间预算，以完整DNS+TCP握手成功为准。避免快速AAAA解析但IPv6不可达时提前丢弃有效IPv4路径；保留FakeDNS拦截和取消。TUN/direct IPv4策略未改。
- 回归先失败后修复：IPv6-only、无A慢查询、AAAA快但不可达/A慢但成功；共5个地址族回归。最终全量1060项，1059通过、1缺历史回放输入跳过、0失败；双端App/Tunnel/Widget签名构建及完整签名校验通过。
- 仅DEBUG、显式启动参数启用的验收记录器记录布尔、时间、内部节点UUID及脱敏报告；不记录地址/凭据/IP。节点诊断顺序执行，最多64个；诊断后重新查询双路公网IP。普通启动不运行额外扫描。
- 独立审查Important“DNS赢家过早取消另一地址族”已修复并回归。Minor保留：第二测试目标直接调用manager，缺少AppState网络轮次复核，故只作辅助线索；公网IP主动取消可能短暂显示查询失败。
- 双端36覆盖安装保留数据；Mac设置、节点ID、当前选择、规则保持不变，订阅仅后台更新`lastUpdatedAt`/`usedBytes`。没有修改节点凭据或恢复云配置。

本机证据：`/private/tmp/qingzhou-build35-acceptance/`中的`tcp-proxy-policy-comparison.log`、`node-tcp-before.json`、`node-tcp.json`、`mac36-first-diagnostics.json`、`mac36-final-diagnostics.json`、`ios36-install.json`、`ios36-launch.log`。最终测试`/private/tmp/qz36-swift-final3.log`，构建`/private/tmp/qz36-{macos,ios}-final2.log`。失败节点名称仅在本机配置及用户沟通中定位，不将私有订阅信息写入版本库。


## 2026-10-27 build35 公网 IP 双路径修复

**结论：工程验证及 Mac 实际双路径通过；手机运行与界面验收待补，不标全部通过。**

- 直连由物理接口系统 DNS 解析并绑定同一接口 TLS；节点出口通过当前隧道固定目标 loopback 入口强制走 proxy，不受规则/直连模式分流影响。正常验证 TLS，拒绝重定向、错误状态、压缩及超限/截断响应；不以另一条路径补失败结果。
- 请求轮次、网络路径及实际配置身份隔离。心跳否定旧配置也清理旧 IP；回归覆盖刷新乱序、切网、断开与两路失败隔离。
- 原 ipapi.co 在真实物理请求中返回403；切换为 HTTPS ipwho.is，保留国家/城市/ISP。接口依据：https://ipwhois.io/documentation 。不上传节点地址、凭据或访问历史。
- 1055项测试：1054通过、1缺历史回放输入跳过、0失败；iOS/macOS App/Tunnel/Widget签名构建与签名校验通过。独立只读审查的1项Important已用失败回归修复；1项Minor保留：主动取消刷新可能短暂显示查询失败。
- 双端已覆盖安装35。Mac实际Tunnel19910来自安装目录，同ID注册仅1处；VPN运行且rule模式时，生产传输代码物理直连返回中国北京、固定入口返回荷兰阿姆斯特丹，IP不同。此项是网络路径实测，不等同于首页完整交互。
- iPhone安装成功，启动被系统Locked拒绝。Mac CUA exact-path两次cgWindowNotFound，状态栏关闭→恢复不能标通过。尚未变更其他代理工具或恢复云配置。

本机证据：`/private/tmp/qingzhou-build35-acceptance/`（实际IP仅保留本机JSON，不入仓库）；测试`/private/tmp/qz35-swift-final.log`，构建`/private/tmp/qz35-{ios,macos}-final.log`。此前各项待验收继续保留。


## 2026-10-26 build34 iPhone 14 Pro运行验收补齐

沿用已安装的1.0(34)，独立应用数据库确认，未重装或修改节点参数。用户延长亮屏后，完成普通启动、启动VPN、仅退出主App再重开、停止VPN四轮，每轮16个状态样本。

| 项目 | 本轮证据与结论 |
|---|---|
| 自动恢复提示 | 四轮共64个样本中，恢复确认和版本列表均未呈现。实际启动静默通过；不等于多设备真实并发云冲突或历史恢复已验收。 |
| 新扩展启动 | Tunnel来自34安装包，PID11034。启动后实际节点与选择一致，请求/实际均rule；远程规则更新触发一次clean restart，23:51:24后采认新配置并稳定连接，不宣称零中断。 |
| 月度采集 | 初始代理1,440,219,459、直连648,308,460字节；重开后代理1,440,278,100、直连648,989,953字节，时间推进到23:52:58，证明本轮有新增字节并保留原账本。未额外下载大文件，统计不是服务商账单。 |
| 主App退出后持续运行 | 23:52:25退出主App，等待22秒，进程快照只见同一Tunnel11034及Widget。23:52:49正常重开，读到23:52:48账本时间，落在主App退出期间；恢复的连接时间/配置ID与退出前一致，初始化后15个样本均connected，后14个样本节点匹配，无重新启动事件。 |
| 停止与收尾 | 停止轮初始化后15个样本均disconnected/running=false，进程快照无Tunnel；账本金额保留。已恢复本轮开始时的未连接状态。自动择优保持原设置，停止后出现正常autoSelected事件，不声称选择始终没变化。 |
| Mac界面补验 | 34首页实际与选择匹配，计时/流量正常；月度页面可打开且总量继续增长，补齐10月23日无法捕获界面的部分。后续关闭弹层时CUA录屏失败，未将窗口关闭→状态栏恢复标通过。 |

时间为北京时间。本机证据目录：`/private/tmp/qingzhou-build34-acceptance-1026/`，关键文件`initial.json`、`started.json`、`reopened-final.json`、`stopped.json`、`processes-main-closed.json`、`processes-stopped.json`、`main-closed-at.txt`。第一次启动测试被自动锁屏阻断的旧轮未计为通过。

仍保留：手机月度页/详情完整UI、手机网页视频及Wi-Fi↔蜂窝、Widget/Live Activity全状态转换、真实跨月/长期耗电、最低系统/小屏/动态字体、Mac真实状态栏恢复，以及多设备云冲突/历史恢复。以上运行采样不能替代这些体验验证。3处旧自动弹窗注释仍为非阻断维护项。

## 2026-10-23 build34 静默 iCloud 恢复

- 启动检查与后台镜像发现云端差异时不再自动弹恢复提示；设置中仍可选择版本、查看差异并确认恢复。冲突暂停上传，保留两边配置，不自动采认不同内容。64项云相关回归通过。
- 工程：1043项（1042通过、1缺历史回放输入跳过、0失败）；iOS/macOS App/Tunnel/Widget编译、开发签名与完整签名验证通过。独立只读审查无阻断；RootView、AppState、CloudSyncCoordinator各有1处旧弹窗注释待清理，不影响执行。
- 安装：Mac `/Applications/Qingzhou.app` 和 iPhone 14 Pro 应用数据库独立确认1.0(34)。旧Mac包及配置留存本机。手机解锁后成功启动，16次只读采样中恢复确认和版本列表均未呈现；VPN当时未连接，读到既有月度账本（代理52,140,369、直连17,373,607字节）。不能将此标为新扩展采集通过。
- Mac手动恢复：启动未弹自动恢复；设置入口成功列出当前r707及4个历史版本，取消返回设置；未执行真实恢复或替换配置。
- Mac验收发现旧扩展误启动：主程序34，而Tunnel进程来自`/Applications/VPN-macOS.app`，Widget来自build33构建目录，月度文件停在02:09。系统共注册11个同ID Tunnel和5个Widget。移除14个旧注册（不删除文件），保留安装目录2个，启停后主程序/Tunnel/Widget均来自`/Applications/Qingzhou.app`。新会话02:47:59启动，月度账本02:48:45更新、内存02:48:49上报，系统Connected。安装后必须核验扩展路径，见[BUILD.md](BUILD.md)。
- 后续02:50采样确认Mac实际nodeID与当前选择一致，请求/实际均rule，月度账本继续更新；桌面UI工具报`cgWindowNotFound`，因此没有把修复后的界面显示或窗口恢复标通过。
- 工具中断：planning-with-files升级时旧3.24.3钩子路径失效，阻断命令和写文件；用户重载后已恢复。期间手机重新锁屏，后续启动采样待解锁；旧UI、跨月与兼容性条目继续保留，不标全部通过。
- 宣发：[AI时代定位与六平台内容包](marketing/2026-10-launch-kit.md)已完成，含搜索词、标题、正文、视频脚本及官方竞品来源，未对外发布。

证据：`/private/tmp/qingzhou-build34-verify/`、`/private/tmp/qingzhou-build34-ios-signed.log`、`/private/tmp/qingzhou-build34-macos-signed.log`、`/private/tmp/qingzhou-build34-acceptance/`。手机初次记录`ios-initial.json`，版本查询`ios-apps.json`，Mac旧注册`mac-extension-registration-before.json`、新扩展采样`mac-new-extension.json`。

## 2026-10-20 build33 月度域名流量（双端已安装，保留未验收项）

包含 build32 的窗口/TCP/节点诊断修复，增加从新内核开始的真实月度域名载荷统计。首页流量卡和连接页可进入，默认本月代理；可筛月份、代理/直连/全部、上下行排序及搜索。保留未知/其他字节，仅存本机最近6个月，不能补算旧账单。范围和误差见 [DOMAIN-TRAFFIC.md](DOMAIN-TRAFFIC.md)。

- 工程：1042项（1041通过、1缺真实历史回放输入跳过、0失败），iOS/macOS App/Tunnel/Widget、开发签名及完整签名验证通过；Go六项race通过。独立只读审查发现的初始化失败永久停采问题已修复为重试/日志节流，并增加45秒未更新提示；复核无剩余阻断。
- 安装：Mac `/Applications/Qingzhou.app` 和 iPhone 应用数据库独立确认 1.0(33)，旧包及配置保留本机回退备份。手机安装成功不等于新隧道已运行；后续远程启动命令25秒超时，未把它标成启动/手机月度采集通过。
- Mac运行：停旧隧道、退出旧App、覆盖更新后恢复安装前最新选择的节点与rule模式，实际配置匹配；主App/Tunnel来自 `/Applications`。安装前后节点身份、选择、设置、订阅和规则相同，仅后台正常测速更新24个时间戳、23个延迟字段。没有恢复iCloud中29节点旧配置（本机32节点）。
- Mac月度页：10:52开始真实记录；页面与文件都有代理/直连字节、域名排行和更新时间。代理→直连切换正确；搜索只过滤排行不缩小总量；布局截图核对可读。当前样本中ChatGPT/OpenAI相关流量占比较大，包含本次对话/调试活动，不能倒推以前整个月的消耗。
- Mac主App退出后持续采集：两次进程快照只有同一个Tunnel PID28839，主App不在；同一内核session的记录时间从11:01:54推进到11:02:16，代理累计从165,738,568到169,511,419字节、直连从32,990,717到33,020,415字节。没有额外大文件下载。证据 `monthly-main-app-closed.json`；随后正常重开主App；之后观测到选择变为HY2、隧道PID/session更新，故不把该段标为同一会话始终不变。新session账本继续累计到代理193,171,849、直连33,925,648字节（11:04:17），记录未清零。最终首页实际与选择匹配、VPN连接；没有擅自恢复旧选择。
- 仍待验收：手机新扩展采集与页面、长期/跨月真实运行、两端Widget/Live Activity、小屏/动态字体/最低系统，以及build32真实窗口关闭后状态栏恢复等旧条目。工程边界测试不能替代这些体验验收，不标全部完成。

证据：`/private/tmp/qingzhou-build33-verify-driver.log`、`/private/tmp/qingzhou-build33-verify/`、`/private/tmp/qingzhou-build33-macos-signed.log`、`/private/tmp/qingzhou-build33-ios-signed.log`、`/private/tmp/qingzhou-monthly-go-final.log`；安装/运行记录 `/private/tmp/qingzhou-build33-acceptance/`（`ios-install.json`、`ios-installed-apps.json`、`ios-launch.log`）。新内核隔离构建日志 `/private/tmp/qingzhou-monthly-framework-build.log`。


## 2026-10-20 build32 工程修复（待与月度流量功能统一安装/验收）

- 主窗口改为稳定 ID 的单 Window，状态栏和 ⌘1 共用 openWindow；重开窗口不重复启动调度器。侧栏与主页面标题显式依赖 App 语言，保留导航树和编辑草稿。
- TCP 探针按物理接口使用系统 DNS-SD 解析，显式 IP 连接；过滤 FakeDNS，最多 4 个备选地址共享总预算；无接口、解析异常、取消不记节点失败，不用经 VPN 的无绑定延迟代替直连。
- 新增节点详情连接诊断：直连/真实代理结果分开，UDP 不测 TCP，无 VPN 不擅自连接；报告只含协议、时间、数值和枚举，不含节点名称、地址、凭据、订阅或原始错误。身份/网络变化、删除节点、停 VPN、取消会丢弃迟到结果。
- 实机证据：旧系统解析抽查 6 个 TCP 节点全为 FakeDNS；最终生产探针同批 6 个均 TCP connected。物理接口能访问本地网关及 223.5.5.5:443，1.1.1.1:443 超时。TCP 成功不代表代理全链路成功，也不能代表 iOS 结果。阿里 DoH 节点查询被自动审批拒绝，未执行；使用系统接口解析后已无需该外部对照。
- 最终工程验证：1033 项，1032 通过、1 项缺真实历史回放输入跳过、0 失败；iOS/macOS App/Tunnel/Widget 及开发签名构建通过。独立审查的多地址问题已补失败回归修复；详情测量与评分同步问题也已修正。
- 尚未安装 build32：用户追加真实月度域名流量统计，后续一起交付。旧待验收条目保持未完成；窗口关闭/最小化/仅设置窗口等真实交互仍须最终复验，CUA 关闭后观察会重新呈现窗口，不能把这个现象当通过证据。

本机证据：`/private/tmp/qingzhou-build32-verify-driver.log`、`/private/tmp/qingzhou-build32-verify/`、`/private/tmp/qingzhou-build32-macos-signed.log`、`/private/tmp/qingzhou-build32-ios-signed.log`、`/private/tmp/qingzhou-oct20/production-probe-final.log`、`/private/tmp/qingzhou-oct20-review-green.log`。

## 2026-10-15 agent 全面验收与 build31 修复（尚未全部通过）

用户授权由 agent 执行验收。本轮先验收已安装 build30，修复实测发现的三处界面问题，再构建并安装 build31 到 Mac 和 iPhone。手机无线安装完成后，用户解锁恢复 USB/CoreDevice 通道；独立查询确认 1.0(31)，普通启动与仅重开主 App 的运行复验通过。iPhone 镜像已获准启用并连通，首页状态已核对；镜像坐标点击故障仍阻碍其余交互验收。下表区分真机结果、工程回归和未覆盖项目。

### 实测发现并修复

- **详情指纹暴露凭据**：旧版直接展示 `Node.identityFingerprint`，其内部连接身份串包含密码/UUID。CUA 复现仅记录是否出现凭据格式，未输出或保存明文。build31 复用既有 SHA-256 身份摘要；安装后相同节点详情不再出现原始凭据串，出现 64 位十六进制摘要。内部身份键、保存格式及节点参数保持不变。
- **择优说明过时**：设置仍描述“最快”“直连绿色节点”，与综合评分、UDP 候选和有界代理复核不符。已更新说明及英文；安装后核对 6 候选/2 复核、连续两轮、地区内综合评分等文字正确。
- **地区开关无障碍名称不完整**：旧 AX 树只有“8 个节点”等数量，无法识别地区。已补地区名称与排除提示；新版中英文 AX 均包含地区、数量和当前开关状态。此项属于辅助功能语义检查，不能代替完整 VoiceOver 人工体验。

### 本轮验收矩阵

| 项目 | 实测/工程证据 | 当前结论 |
|---|---|---|
| 工程回归 | build31 全量 1017 项：1016 通过、1 缺真实历史回放输入跳过、0 失败；iOS/macOS App、Tunnel、Widget 全部构建通过 | 通过；未新增文案镜像单测，隐私绑定用旧/新安装界面对照复验 |
| Mac 安装、启停与数据保留 | 已安装 1.0(31)，三进程来自 `/Applications/Qingzhou.app`；VPN Connected，实际节点匹配、rule 模式；最终节点配置、订阅、规则与全部设置均与验收前一致 | 通过；临时深色/英文/全局模式已恢复 |
| 手机部署与基础运行 | iPhone 14 Pro / iOS 27.0，独立查询版本31。USB恢复后普通启动16次采样，终态connected、running=true、实际节点匹配选择、请求/实际均rule；仅结束主App后重开，Tunnel PID22934保持，16次采样中初始化后15次均connected且匹配，只有adopted事件 | 安装、普通启动和仅主App重开保持连接通过；停止曾观察到disconnected，但该轮只获得9次采样，强制重开路径另见下文 |
| Mac 手动测速/择优 | 28 节点含 25 TCP、3 HY2；排除 1 个地区节点，报告覆盖 24 个 TCP。手动择优 4 候选，代理请求 6 次（2 成功、4 失败，含 2 次备用复核），实际切到 HY2 | 手动全量覆盖、UDP 候选与说明/实际状态一致通过；TCP 可用性另见诊断 |
| Mac 定时预算/防抖 | 自动调度报告最多 24 组 TCP，本机合格 TCP 正好 24；3 个代理候选全部成功，候选领先超过8分但仅1/2轮，保持当前节点 | 本机定时与保持行为通过；大池轮换/5分钟复用仅工程回归覆盖 |
| Mac HTTPS 连通与路径 | HY2 节点下 `curl --noproxy '*' --ipv4` 对 Google/YouTube HEAD 均200；FakeDNS映射与access log核对均 `tun-in -> proxy`，默认路由为轻舟utun | 这两次HTTPS请求通过；不等于完整浏览器/视频或全部线路通过 |
| 节点与模式切换 | HY2切换后实际节点匹配；本次会话重启，不能当零断流证据。规则→全局→规则，实际模式逐次匹配 | 状态一致性通过；QUIC自动调整可要求重建会话，原地快路径未独立验收 |
| iCloud版本界面 | 真实5版本列表打开、Escape取消、重开、选择当前版本后出现配置差异/确认提示，点击暂不恢复；节点/订阅/规则未被替换 | 呈现、确认和取消通过；未覆盖真实历史恢复、离线重试与多设备同时冲突 |
| 近期下载观测 | 初始隧道会话中观测由未知变为约325KB/s，31重新连接后也积累到约330KB/s；没有额外大文件下载 | 积累与展示通过；直连排除、30分钟过期与热切换归属依靠工程测试，本轮未完整实测 |
| 界面与辅助功能 | Mac深浅色、长说明换行、搜索、详情取消、报告展开、新中英说明与地区AX标签核对；手机首页显示VPN已连接、实际节点与选择一致、规则模式、29节点，计时和流量更新，15:41显示连接约51分钟 | 所列部分通过；手机详情/设置未完成交互复验；Mac英文切换后边栏/页面标题仍中文，见剩余问题 |
| 资源 | build30交互期间124秒60组采样：App CPU中位1.6%、RSS最高244.3MiB；Tunnel CPU中位2.25%、RSS最高90.5MiB，样本中包含测速负载 | 有界观测已记录，不能作为长期耗电/泄漏验收结论 |
| Widget / 手机网页 / 兼容性 | Mac通知中心读取因CUA超时未完成；iPhone镜像已连通，主App外可见Live Activity状态与计时，但点击报noWindowsAvailable，Safari网址提交也未取得可靠结果；仅有iOS26.5模拟器运行时 | 完整小组件/Live Activity状态转换、手机网页/视频、Wi-Fi↔蜂窝、小屏/动态字体、最低iOS17/macOS14仍未完成验收；网址输入异常不作为节点不可用证据 |

### 网络诊断与剩余问题

1. **TCP差异仍未解决**：本次物理接口TCP测速24个均失败。系统解析原节点域名落在198.18/15池，无绑定socket可连接而物理接口连接超时。进一步诊断首次因“将私有节点域名发送到公共DNS”被自动审批拒绝，明确告知后用户授权这次DNS/TCP对照。获准执行结果：生产域名探针超时，阿里DNS返回的真实IPv4地址探针也超时。因此不能只归因FakeDNS，更不能据此判定全部节点失效。本轮没有修改DNS、路由或节点参数。
2. **动态语言切换不完整**：Mac设置正文和新辅助功能标签可立即变英文，但边栏及当前页面标题仍中文。本轮已恢复简体中文；此一致性问题仍待修复，不标全语言体验通过。
3. **工具与设备边界**：早先无线安装后的启动通道故障已在USB恢复后解除，CoreDevice仍偶发进程查询超时。用户已明确允许启用iPhone镜像，并进一步澄清“你继续验收，我暂时不操作手机”，此前因主语歧义触发的自动审批拒绝已解决。镜像能读画面、用菜单/键盘打开App，但坐标点击持续报`noWindowsAvailable`，重建CUA会话后仍复现；Safari网址输入/提交不可靠，未取得可认定通过或失败的网页结果。Mac通知中心的CUA调用曾长时间未返回后失败。上述工具限制仍妨碍完整交互验收。
4. **生命周期诊断边界**：`--terminate-existing`强制重开曾报error10004，前一轮停止记录仅9次采样。未取得对应时段的新崩溃/Jetsam证据。`memoryWarning`来自`AppState.syncTunnelMemory()`转记隧道扩展的内存阈值计数，可包含历史补记，不能据此推断主App被系统杀死。后续仅结束已核对的主App PID、再普通启动的测试保持同一Tunnel进程；重开报告中的会话起点为14:50:37，早于15:13的本次重开，采样期间实际激活ID稳定且未出现重配事件。本轮没有据不完整证据调整内存或协议策略。

证据（均为本机临时文件，私有配置备份不入Git）：`/private/tmp/qingzhou-build31-verify.log`、`/private/tmp/qingzhou-build31-swift-tests.log`、`/private/tmp/qingzhou-build31-macos-signed.log`、`/private/tmp/qingzhou-build31-device.log`、`/private/tmp/qingzhou-build31-macos-signing-check.json`、`/private/tmp/qingzhou-build31-signing-check.json`、`/private/tmp/qingzhou-build31-macos-install.json`、`/private/tmp/qingzhou-build31-macos-final-state.json`；本轮真机诊断在`/private/tmp/qingzhou-build30-full-acceptance/`（`mac-tun-web-check.json`、`mode-global.json`、`hot-switch-summary.json`、`mac-resource-samples.json`、`probe-diagnostic.log`）。Mac30回退包保存在`/private/tmp/qingzhou-macos-build30-backup/Qingzhou.app.saved`。

手机31部署及运行证据：`/private/tmp/qingzhou-build31-ios-wireless-install.log`（InstallComplete）、`/private/tmp/qingzhou-build31-ios-installed-version.json`及`/private/tmp/qingzhou-build31-ios-connected-apps.json`（独立查询）、`/private/tmp/qingzhou-build31-ios-start-normal-state.json`（普通启动16采样）、`/private/tmp/qingzhou-build31-ios-normal-reopen-2/summary.json`及同目录进程/采样记录（仅主App重开）。早先失败/不完整记录保留在`/private/tmp/qingzhou-build31-ios-start-launch.log`、`/private/tmp/qingzhou-build31-ios-stop-state.json`与`/private/tmp/qingzhou-build31-ios-start-launch-final.log`；不以它们覆盖后续通过项，也不将未查明的异常标为已解决。


## build30 统一安装与验收（2026-10-15，iOS/macOS已安装，基础运行通过）

累计包含build26–29的改动，本批增加真实择优编排的合成事件回放、每轮24个TCP配置身份的自动预算、5分钟增量复用、别名共享测量与轮换探索记忆保护。手动测速/择优仍全量，正常领先仍按既有8分/2轮判断；没有新增短间隔后台探测。

工程验收：新增22项回归，最终1017项测试（1016通过、1缺真实历史回放输入跳过、0失败），iOS/macOS主App及Tunnel/Widget编译成功，独立只读复审无剩余问题。内置六场景及外部JSON示例回放均通过；80节点、4轮间隔60秒的场景使用249次TCP握手，旧全量方式理论960次。这只是该场景请求数，不代表真实能耗或恢复速度。

两端开发签名1.0(30)与App/Tunnel/Widget的目标设备、有效期、App Group及完整签名校验通过。iOS最终包：`/private/tmp/qingzhou-build30-device/Build/Products/Debug-iphoneos/Qingzhou-iOS.app`。手机重新接通后覆盖安装成功，独立设备应用查询确认由25更新到30；不再等待build29那次失败上传。

- [x] **iOS安装与基础启停**：设备确认1.0(30)，旧VPN停止终态为disconnected；启动新隧道后16次采样终态connected、running=true、实际节点匹配选择、实际/请求均rule。主App、Tunnel与Widget均来自新安装目录。退出验收参数后正常重开主App，Tunnel PID21458保持。此项未测试手机浏览器/流媒体可用性。
- [x] **macOS安装与基础运行**：`/Applications/Qingzhou.app`由19更新到30，正常退出旧App和VPN后替换，恢复原节点。首页版本30、实际节点匹配、流量持续更新；Google 585ms、YouTube 1833ms为本次App内连通性测试结果，不是性能基准。系统VPN Connected，主App/Tunnel/Widget均运行安装目录中的30。
- [x] **macOS小组件版本**：清理5处旧开发目录中的同ID注册、重新注册安装路径扩展，实际Widget进程已改用`/Applications/Qingzhou.app`。未删除旧构建或小组件设置，视觉一致性仍待体验。旧19应用回退副本保留在`/private/tmp/qingzhou-macos-build19-backup/Qingzhou.app.saved`。
- [ ] **剩余基础体验**：手机常用网站/视频、两端Widget及Live Activity视觉状态一致。Mac原有系统代理设置保留；本次网站测试不用于单独证明出口归属或全部流量路径。
- [ ] **自动预算与手动全量**：前台运行并等到自动择优，查看“最近一次择优”的复用/暂缓说明；大池分轮覆盖。点手动测速/择优时仍遍历所有未排除的TCP配置；同配置别名结果一致。
- [ ] **择优和失败保护**：选择说明与实际出口一致；全链路未确认保持原选择，资源/通信异常不批量标坏；当前节点双目标失败且有测通替代时恢复。小幅抖动不频繁切换，正常领先仍需独立两轮。
- [ ] **网络切换**：测速期间Wi-Fi→蜂窝→Wi-Fi，旧路径结果不回填；新路径重新测量。系统未报告的底层漫游仍属已知边界。
- [ ] **云恢复呈现**：设置→iCloud→立即恢复，列表打开/关闭重开/失败重试正确；取消不改本地配置。实际恢复另确认所选备份，多设备版本冲突另验。
- [ ] **近期下载观测**：同一初始隧道节点代理下载跨至少3个活跃分钟后查看详情；直连不贡献，30分钟无样本回到未知；热切换后待新隧道会话重新积累。
- [ ] **体验与资源**：小屏、动态字体、深浅色及VoiceOver可读；记录真实网络的切换结果、耗时与耗电，验证大池轮换的发现延迟是否可接受。

用户此前暂缓的“部分节点不能正常上网”差异诊断仍未解决，不因本批工程验证而勾通过。回放工具及指标边界见[事件回放说明](SELECTION-REPLAY.md)。

证据：`/private/tmp/qingzhou-build30-verify.log`（原生构建与首轮全量）、`/private/tmp/qingzhou-build30-swift-tests-final.log`（回放指标补修后最终全量）、`/private/tmp/qingzhou-build30-device.log`、`/private/tmp/qingzhou-build30-signing-check.json`、`/private/tmp/qingzhou-build30-replay/report.md`。

部署与运行证据：`/private/tmp/qingzhou-build30-ios-install.json`、`/private/tmp/qingzhou-build30-ios-installed-apps.json`、`/private/tmp/qingzhou-build30-ios-stop-state.json`、`/private/tmp/qingzhou-build30-ios-start-state.json`、`/private/tmp/qingzhou-build30-ios-normal-summary.json`；Mac见`/private/tmp/qingzhou-build30-macos-signing-check.json`、`/private/tmp/qingzhou-build30-macos-install.json`与`/private/tmp/qingzhou-build30-macos-running.json`。本轮仅部署及记录，无产品源码改动。

## build29 统一安装与验收（2026-10-15，等待设备重新连接）

合并build26–29：云同步任务协调、择优解释、全链路可用性保护、网络路径会话隔离、测量时效、近期代理下载观测及6候选/2复核预算。工程验收：新增30项回归，995项测试（994通过、1缺真实回放输入跳过、0失败），iOS/macOS主App及Tunnel/Widget通过。只读复审2项Important、1项Minor均由实际失败回归复现并修复，复审无剩余问题。

开发签名1.0(29)与App/Tunnel/Widget的目标设备、有效期、App Group校验通过。最终包保存在`/private/tmp/qingzhou-build29-device/Build/Products/Debug-iphoneos/Qingzhou-iOS.app`。无线覆盖安装上传中断（AFC Write error 30），随后设备不再被libimobiledevice发现；CoreDevice通道仍报RemotePairingError4。未取得InstallComplete或设备版本29证明，最后确认安装版本仍25。已请求用户解锁并保持同一Wi-Fi，或接USB。此处不能标安装/真机验收通过。

设备连通后由agent继续覆盖安装、独立查版本、尝试启动与DEBUG只读运行记录。用户统一验收：

- [ ] **新扩展与基础连接**：确认1.0(29)，关开一次VPN，用先前已知正常节点访问常用网站，首页实际节点/模式和流量正常。
- [ ] **择优与说明**：VPN开启，在节点页点择优，展开“最近一次择优”；最多6候选+2复核，选择说明与实际连接一致。失败不能冒充出口已验证。数据不足显示中性分，UDP不按TCP失败淘汰。
- [ ] **切换网络**：测速期间从Wi-Fi切到蜂窝，再切回；旧结果不能覆盖新网络，重测后才有新值。系统无法感知的底层漫游不在静态保证内。
- [ ] **云恢复呈现**：设置→iCloud→立即恢复，检查版本列表能打开、关闭后重开、失败后重试；加载结束不自己关闭，取消不改本地配置。实际恢复另按所选备份确认。
- [ ] **近期下载观测**：使用同一初始隧道节点，正常代理下载跨至少3个活跃分钟后查看详情；直连下载不贡献，30分钟无有效样本回到未知。热切换后计数归属不明，暂不新增带宽观测，重启隧道后重新积累。

小屏/动态字体/VoiceOver、真实能耗与线路性能仍需实际体验。此前“部分节点不能正常上网”的差异诊断仍按用户要求搁置，不由本次工程检查推断已解决。

证据：`/private/tmp/qingzhou-build29-verify-final.log`、`/private/tmp/qingzhou-build29-device.log`、`/private/tmp/qingzhou-build29-install-wireless.log`、`/private/tmp/qingzhou-build29-install-coredevice.log`。

## build28 可用性保护（2026-10-15，未安装/未真机验收）

本轮增加代理失败阶段、双目标有界复核与5分钟进程内冷却。全链路未确认保持原选择，当前节点双失败且有测通替代时允许即时恢复；成功复测和会话变化清除冷却。UI显示真实请求、复核、条件不足与冷却计数。工程检查：新增29项回归，965项测试（964通过、1缺真实回放输入跳过、0失败），iOS/macOS主App与Tunnel/Widget编译成功。独立只读复审无剩余Critical/Important/Minor。尚未开发签名或安装，手机最后确认仍25；这些结果不能代表真机效果。

- [ ] 代理精选无成功结果时，原选择与实际连接保持；日志/报告不显示为已验证的新节点。
- [ ] 单目标失败但备用成功，不显示节点永久失效；分数不混合两个目标的当轮延迟。
- [ ] 当前节点双目标失败、有测通替代时，自动路径能提交新选择，首页按真实回执更新。
- [ ] 内存护栏、无扩展会话/通信超时停止精选，保留旧测量；不出现批量“坏节点”。
- [ ] 冷却5分钟后、手动成功复测后、会话重连后可恢复候选；退出App后不持久化处罚。
- [ ] 测速期间重连、取消、编辑节点、关闭精选、手动重测，不被旧轮覆盖。
- [ ] 小屏/最大动态字体/暗色/VoiceOver下报告可读，长节点名不截断关键原因。


## build27 择优解释与测量诊断（2026-10-14，未安装/未交互验收）

节点页新增“最近一次择优”可展开记录，按真实选择/保持分支说明，保存当轮排名分数与地区筛选证据。UDP未测、代理失败/中断和保留初选结果分别表达；当前节点选择与隧道实际生效分开。详情评分标题改为“评分参考”。不增加探测，不改变权重/候选/切换门槛，不上传报告。

工程检查：19项新增回归；936项测试（935通过、1缺真实回放输入跳过、0失败），iOS/macOS主App及Tunnel/Widget编译成功。独立只读审查的排名证据/地区/UDP取消与保持偏好问题均实际RED并修复，复查无Critical/Important。本机编译不能代表UI可读性或真实网络效果；手机最后确认仍25，交互验收继续暂缓。

- [ ] 节点页手动择优后查看记录，已选/保持/无合格测量原因符合本轮实际结果；展开后关闭/重开仍显示同一轮。
- [ ] 代理精选失败或中途停VPN时，真实尝试数量仍显示，保留初选不会说成确认可上网；UDP未测不计TCP失败。
- [ ] 择优期间更改地区/评分偏好，报告保留真实候选筛选依据，保持判断说明对应实际判断档位；随后改设置不会重算旧报告。
- [ ] iOS小屏/最大动态字体、横屏、深浅色及VoiceOver，长名字/英文解释不裁切；macOS展开/键盘与窗口缩放可读。
- [ ] 首页实际节点与择优选择分开：VPN切换失败不把报告“已选择”当作已生效。

## build26 云异步任务协调（2026-10-14，本机验证完成，未安装）

启动检查、下载重试、镜像及恢复任务由`CloudSyncCoordinator`统一管理。关闭同步后旧读取不能回写状态/提示；显式恢复等待旧云写返回，背景镜像不能打断恢复。恢复前备份失败保留本机配置，读取期间本地编辑或候选内容变化要求重新确认。镜像只上传对应本地保存成功的固定快照，避免旧保存结果授权未落盘的新编辑。

工程检查：新增20项可控交错与Observation测试；917项测试（916通过、1缺真实回放输入跳过、0失败），iOS/macOS主App及Tunnel/Widget编译通过，独立只读审查的问题已由实际失败回归复现并修复，复查无未解决项。本机产物未签名/安装；手机最后确认1.0(25)，交互验收按用户要求暂缓。

- [ ] 安装build26后，在云数据加载期间关闭同步，保持关闭状态且不出现旧恢复提示；重新开启只显示本轮结果。
- [ ] 确认恢复历史版本后检查规则/节点及重开App后的本地数据，云端只回推已成功保存的恢复内容。
- [ ] 两设备交错更新：列表选择/确认后另一设备写了新revision时，不覆盖新云文档；更新列表重新确认后再恢复。
- [ ] 延续build25版本列表打开/关闭/重试/候选确认交接验收；VPN、Widget及网络切换仍分别验收。

## build25 云恢复呈现边界（2026-10-14，已安装，用户暂缓交互验收）

`CloudRestoreCoordinator`提取版本列表、待交接候选和确认提示的状态；读取结果仅接受当前轮次，关闭重开/连续重试后的旧结果丢弃。恢复所选候选及覆盖上下文原样保留，云镜像和恢复IO没有迁移。

工程检查：897项测试（896通过、1缺真实回放输入跳过、0失败），iOS/macOS主App及Tunnel/Widget编译通过；新增6项状态交错测试和3项Observation通知/隔离回归。用户推迟安装，今晚未查询或操作手机，最后已确认安装版本仍为build24。本机编译不能代替以下验收。

安装追加记录：用户恢复部署授权后，iPhone14Pro无线开发版安装成功，installation_proxy返回InstallComplete/Complete，独立应用列表查询确认1.0(25)。覆盖安装，未卸载旧App或执行云恢复。CoreDevice无线远程调试通道仍报RemotePairingError4；安装成功不能据此标启动、VPN或以下UI交互通过。证据：`/private/tmp/qingzhou-build25-install-wireless-developer.log`与`/private/tmp/qingzhou-build25-installed-wireless-final.plist`。

- [ ] 安装build25后，立即恢复按钮及时呈现列表，加载成功/失败不自动关闭列表。
- [ ] 加载中关闭并重新打开、失败后重试，列表显示本轮结果，不被旧结果或旧错误覆盖。
- [ ] 点选历史版本后，列表完全关闭再弹确认；取消不恢复，确认恢复的是所选版本。
- [ ] 两设备交错写入云文档，版本列表展示后出现的新revision仍受条件保存保护。

## build24 规则刷新与生命周期验收（2026-10-14）

设备：iPhone 14 Pro，iOS 27.0，开发签名1.0(24)，设备版本查询确认。工程检查通过：888项测试（887通过、1项缺真实回放输入跳过、0失败），iOS/macOS主App及Tunnel/Widget编译通过，iOS签名校验通过。独立审查发现的在途重配竞争已由失败回归复现并修复。

- [x] 启动后系统connected、主App运行态为true、扩展实际节点与选择匹配，规则模式一致。
- [x] 仅结束主App PID后重开两次：同一Tunnel PID14526、同一实际激活ID、会话起点持续为2026-10-13T17:48:22Z；远程规则重新加载2205条但没有full重配/重启事件。
- [x] 远程规则首次刷新按实际规则摘要比较：已有相同规则时不重启；第一次从无远程规则加载到新规则时仍重配。规则顺序/目标改变、旧扩展回退和在途请求交错另有自动化回归。
- [x] 两轮停止/启动：停止采样终态均为disconnected/主App关闭/无实际配置，进程检查无Tunnel；启动终态均connected、实际节点和rule模式匹配。首次真正加载远程规则可有一次必要全量重配。
- [ ] 小组件/Live Activity视觉一致性、手动换节点/切策略、Wi-Fi/蜂窝、多设备iCloud与最低OS仍需分别验收。

证据：无凭据状态快照`/private/tmp/qingzhou-build24-recorded/`；两次仅主App重开`/private/tmp/qingzhou-targeted-reopen/report.json`与`/private/tmp/qingzhou-targeted-reopen-logs/report.json`。使用`devicectl launch --terminate-existing`的整包强制重开路径曾观测到扩展更换，不能直接用来判定仅主App重开失败；后续该项仅结束已核对的主App PID，保留扩展再launch。当前未据此改动内存或节点协议策略。

## build22 会话协调器首步提取（2026-10-13）

实际配置采认状态由独立`TunnelSessionCoordinator`拥有，AppState委托采认、回执及心跳处理；VPN系统操作、异步启停和云同步编排仍在既有位置。

工程验证：`scripts/verify.sh`通过，878项测试（877通过、1项缺真实回放输入跳过、0失败），iOS/macOS主App及Tunnel/Widget编译通过；新增7项会话状态交错测试及1项Observation通知回归。独立只读审查未发现本轮重要问题。上述结果不能替代真机验收。

- [ ] 两轮远程启停：扩展每次启动成功，停止后不被On-Demand意外拉回。
- [ ] 保持隧道运行时重开主App：同一扩展继续运行，实际节点与计时正确恢复。
- [ ] 手动换节点、切策略后：界面及Widget/Live Activity更新为实际配置，失败保持原状态或显示未知。

真机执行记录：2026-10-13，iPhone 14 Pro，开发签名build22安装成功，设备应用版本查询确认1.0(22)，签名及目标UDID/AppGroup/VPN描述文件校验通过。远程启动请求被iOS以`Locked`拒绝，手机仍需用户解锁；本轮尚未启动应用或执行成功的VPN启停/重开步骤，不勾通过。build21安装与启动的既有证据保留在下节。

## build21 配置生效边界（2026-10-13）

安装与启动记录：2026-10-13，iPhone 14 Pro，开发签名1.0(21)安装成功；设备版本查询与主App/Widget进程检查通过。USB日志确认新隧道扩展启动、xray-core 26.6.27运行；用户反馈部分节点能上网、部分不能，节点差异按用户要求暂时搁置，尚未解决。以下完整VPN运行/切换项仍待验收。

- [ ] 连接A后选配置非法的B：旧连接和下次On-Demand启动配置仍为A；首页实际连接显示A，选择保留B供修改/重试。
- [ ] 选B期间继续下载：流量峰值不记到未生效B；换出口成功后才归属B。
- [ ] 杀掉重开App、从小组件开VPN：实际连接从扩展会话恢复，未知时不拿界面选择冒充。
- [ ] 切QUIC策略或trojan↔Hysteria2：按扩展实际routing值决定是否全量重启；超时不能显示切换成功。
- [ ] 首页、Live Activity和小组件已连接节点名一致；缺旧扩展字段时明确保留未知。

本批完成现有流程的请求/实际配置分离；隧道与云协调器的大规模提取另立专项。

## build20 稳定化回归（2026-10-12）

以下只勾真机实际结果；编译/单测不能替代此表。验收时记录平台、系统、设备、build号。

- [ ] 错误订阅（HTML/HTTP错误/全不支持协议）：旧节点、排除与当前选择保留；合法空订阅仍可清空。
- [ ] 测速期间删除/导入/排除节点、重新点选当前节点：结果不会回滚这些操作。
- [ ] 均衡/省流量档：更稳或更省但略慢的评分最优节点可生效；自动轮仍须综合分差连续两轮。
- [ ] UDP-only Hysteria2：代理实测成功后能参与择优，普通TCP测速不再给它错误可用性结论。
- [ ] iCloud两设备交错编辑：新云版本保留并提示；明确恢复历史版会回推，但列表呈现后的新revision不会被覆盖。
- [ ] macOS安装build20后包内没有Filter system extension；既有过滤配置仍按停用流程关闭。
- [ ] 隧道持续流量、手动/自动换节点、App杀掉重开、小组件启停、Wi-Fi/蜂窝切换正常。
- [ ] 支持下限iOS17/macOS14设备验证；新框架最低部署版本已明确，但需实际系统运行确认。

可复用工程检查：`./scripts/verify.sh`（SPM + XcodeGen + iOS/macOS targets，无签名）。

后续架构专项：逐步提取隧道/云同步协调器；build20未包含配置请求/实际生效分离，build21记录见上。

> 2026-07-03 决策：组织版 Apple Developer 账号已注册完成，原「#11B 等 App Store 正式版再验收」
> 策略**取消**——所有待验收项**现在就验收**，用 TestFlight / 开发版真机即可，不再等正式版。
>
> 用法：逐项执行「操作步骤」，对照「预期结果」，通过就把「验收状态」勾上并注明日期/设备。
> 一项不过就在该项下面记现象（截图/日志路径），别整批标失败。
> 相关背景见 [ROADMAP.md](ROADMAP.md) 当前状态小节。

**通用前置条件**（下面每项默认都需要，不再重复写）：

- iPhone 真机（VPN 扩展模拟器跑不了）+ Xcode 开发版安装或 TestFlight 构建
- 至少一个真实可用节点 / 订阅源
- 装完新构建后**关开一次 VPN**，确保旧扩展进程已被替换

## 功能速览（每项是什么 / 解决什么问题）

| # | 功能 | 一句话：是什么 / 解决什么 |
|---|---|---|
| 1.1 | 经代理延迟 | 原测速只测「手机→节点」的直连 TCP（可达≠可用）；这项让扩展里的 xray **真实走该节点**请求 `google.com/generate_204`，测出用户体感的端到端延迟——直连快但出口绕路 / 密码错的「假好节点」现原形 |
| 1.2 | 配置预检 | 热切换前先校验新节点配置，坏配置**不拆在跑的隧道**——解决「切到坏节点直接全网断」的事故 |
| 1.3 | 代理/直连拆分 | 规则模式下首页流量卡分开显示走代理 / 走直连的字节和占比——回答「我的规则到底分流了多少」 |
| 1.4 | 节点导出 | 节点反向导出为分享链接——解决「配置进得来出不去」，可迁去 v2rayN 等其他客户端 |
| 2 | 流量波形 | 首页实时上下行速率波形，数据来自扩展 TUN 层逐字节计数（曾有并发 bug 算错速率，故留真机确认） |
| 3 | S2 关闭 | 路线图最老的一项「真机经隧道访问 google.com」，日常使用早已覆盖，口头确认即关闭 |
| 4 | iCloud 弹窗降噪 | 解决「每次打开 App 都弹恢复确认」：内容一致静默采认 + 拒绝过的版本不再弹；仅云端**真有**用户内容变化才弹 |
| 5 | 隧道状态采认 | 解决「杀掉重开 App 后开关假显示关闭（流量其实还在代理）」：启动时与系统 VPN 真实状态对齐 ✅ 已远程实证 |
| 6.1-6.4 | 小组件全家桶 | 不打开 App 也能看状态 / 一键启停：主屏三尺寸、锁屏、iOS 18 控制中心、macOS 通知中心 |
| 6.5 | 快捷指令 + Siri | 开/关/切换三个动作零配置出现在快捷指令 App，Siri 说「开启轻舟」即连 |
| 6.6 | 状态查询动作 | 给自动化做条件分支：「如果未连接才开启」，避免重复启动 |
| 6.7 | macOS 打开 App 自动连 | macOS 快捷指令没有「App 打开/关闭」触发器，我们原生实现：打开指定 App 自动连、全退自动断（只断自动拉起的会话） |

---

## 1. #11B libXray 能力接入 · 四项（已合 main @ 1106005）

> 背景：合并后 526 单测全绿 + iOS/macOS 双平台编译通过，但四项功能都没在真机上人工验收过。

### 1.1 经代理延迟

- **前置条件**：VPN 已开启且节点可用；设置页诊断区可见扩展内存 footprint
- **操作步骤**：
  1. 节点页长按某节点 → 「测经代理延迟」
  2. 工具栏「⋯」→ 批量测经代理延迟，观察进度
  3. 测速过程中去 设置 → 诊断区 看扩展内存 footprint
  4. 关闭 VPN，回到节点页确认入口状态；再跑一次原直连测速
- **预期结果**：
  - 长按单测后该节点出现**第二个延迟 chip**（经代理延迟，与直连延迟并列）
  - 批量测速有进度反馈，全部节点跑完
  - **扩展内存 footprint 不逼近 40MB**（50MB 硬上限，超了系统杀进程=断流）
  - 关 VPN 时「经代理延迟」入口禁用；原直连测速行为不变
- **验收状态**：
  - [x] 通过（2026-07-03 · 用户真机验收 OK）
  - 2026-07-03 首轮反馈两处 UI 问题，已修待复看：①窄屏两枚延迟 chip 互挤 → 改竖排
    （上直连下经代理，永不互挤）；②新增「⋯」菜单 → 「什么是经代理延迟？」科普弹窗。
    另：自动择优现在默认用经代理延迟精选（设置 → 自动化 可关），顺带验证

### 1.2 配置预检 + 连通性哨兵

> ⚠️ 2026-07-03 首轮打回澄清：预检只拦「**配置不合法**」（畸形参数 / 缺字段 / 端口越界），
> 拦不了「**配置合法但节点是死的**」——密码错误的 trojan 节点 xray 照样正常启动、系统显示
> 已连接，但流量石沉大海（trojan 等协议的服务端不回「认证失败」）。这正是首轮用「改错密码」
> 造坏节点时看到「能连上、无报错、实际没网」的原因。已补**连通性哨兵**堵上盲区：
> 连接 / 热切换成功后自动经隧道访问一次 generate_204，两次失败 → 弹「已连接但无法访问外网」
> 警告 + 排查建议（直连模式不探测，避免误报）。

- **前置条件**：两种坏节点各一个：**A 配置非法**（端口改成 0 / 删掉必填参数）、
  **B 配置合法但不可用**（密码改错）；外加一个好节点
- **操作步骤**：
  1. 连着好节点时，切换到 A → 观察提示与连通性（开着持续 ping 更直观）
  2. 连着好节点时，切换到 B → 等 5–15 秒观察
  3. 关 VPN → 直接选 B 冷启动 → 等 5–15 秒观察
- **预期结果**：
  - 切 A：提示「已保持当前节点连接不变…」且**不断网**（预检拦下，旧隧道保留）
  - 切 B / 冷启 B：连接会建立（预检拦不了这类，正常），但十几秒内弹出
    「VPN 已连接，但通过当前节点无法访问外网…」警告
- **验收状态**：
  - [x] 通过（2026-07-03 · 用户真机验收 OK）

### 1.3 代理 / 直连流量拆分（QueryStats）

- **前置条件**：规则代理模式；VPN 开启并产生一些混合流量（访问国内站 + 国外站）
- **操作步骤**：
  1. 规则模式下开 VPN，浏览若干国内 + 国外网站
  2. 回首页看流量卡
  3. 关 VPN，等几秒再看流量卡
  4. 顺带观察：VPN 每次启动是否正常（metrics inbound 拿不到端口时应静默不开统计，
     不能影响 VPN 启动）
- **预期结果**：
  - 首页流量卡出现「代理 / 直连」行 + 各自占比，数字随访问增长
  - 关 VPN 几秒后「代理 / 直连」行消失
  - VPN 启动稳定，无因统计端口问题导致的启动失败
- **验收状态**：
  - [x] 通过（2026-07-03 · 用户真机验收 OK；macOS 端 Claude 截图同步确认）

### 1.4 节点导出（反向导出分享链接）

- **前置条件**：节点列表里有多种协议的节点（trojan / vmess / vless / ss / hy2 尽量都有）
- **操作步骤**：
  1. 单节点 → 「复制分享链接」→ 粘贴回「添加节点」
  2. 「导出全部节点链接」→ 全部粘贴回「添加节点」
  3. （加分项）把导出的链接粘到其他客户端（v2rayN 等）导入一次；
     再从其他客户端导出链接粘回轻舟
- **预期结果**：
  - 粘回后**全量解析成功**，节点参数（协议/主机/端口/加密/传输层参数）与原节点一致
  - 与其他客户端互导无字段丢失（加分项，不阻塞验收）
- **验收状态**：
  - [x] 通过（2026-07-03 · 用户真机验收 OK）

---

## 2. 流量波形（a1）真机验证

- **前置条件**：VPN 开启，节点可用
- **操作步骤**：
  1. 开 VPN，首页看流量波形卡
  2. 跑一个大流量场景（在线视频 / 大文件下载）
  3. 停止流量，观察波形回落
- **预期结果**：波形随真实流量起伏（不是平线/假数据），字节数持续增长，停止后波形回落到接近零
- **验收状态**：
  - [x] 通过（2026-07-03 · 用户真机验收 OK）

---

## 3. S2 真机隧道连通性测试 · 正式勾掉

> 这是 ROADMAP 里挂了很久的「S2 唯一未完成项」（iPhone 真机访问 google.com 成功，
> 见 [S2-TESTING.md](S2-TESTING.md)）。实际上日常真机使用早已覆盖该场景，
> 本项只需用户**确认一句**即可正式关闭。

- **操作步骤**：确认「日常已在 iPhone 真机上用轻舟开 VPN 正常访问 google.com 等境外站点」属实
- **预期结果**：属实即通过
- **验收状态**：
  - [x] 确认通过，S2 正式完成（2026-07-03 · 用户确认）

---

## 4. iCloud 恢复弹窗降噪（commit 54aae48）

> 修复内容：云端与本地内容哈希一致时**静默采认**不弹窗；点「暂不恢复」按云端 revision
> 持久化记忆；只有云端**真有用户内容变化**才再次弹恢复确认。
>
> ⚠️ **常见误解（2026-07-03 验收时踩过）**：在**本机**删订阅 → 杀掉重开 → 不弹恢复确认，
> 这是**预期行为**，不是 bug。本地编辑（包括删除）是权威操作，会以更高 revision 镜像上云，
> 云端不比本机新，自然不弹。**误删找回**走：设置 → iCloud 同步 → 「立即恢复 iCloud 数据」→
> 版本列表选删除前的历史版本（每份带「N 订阅 · M 节点」计数，一眼识别）。
> 启动弹窗只服务一个场景：**云端比本机新**（另一台设备改过配置 / 卸载重装 / 新设备）。

- **前置条件**：iPhone + Mac 同一 iCloud 账号，两端都装有包含该修复的构建，iCloud 保险柜已启用
- **操作步骤**：
  1. 制造一次恢复确认弹窗（如 Mac 改配置后 iPhone 冷启动），iPhone 弹出恢复确认时点**「暂不恢复」**
  2. 杀掉 iPhone 主 App，重新打开
  3. 在 Mac 上**改订阅**（真实内容变化），等同步后杀掉 iPhone App 重开
  4. 在 iPhone 上执行一次恢复；然后在 Mac 上**只改主题再改回去**（内容净变化为零），
     杀掉 iPhone App 重开
- **预期结果**：
  - 步骤 2：**不应再弹**恢复确认（拒绝已按 revision 持久化）
  - 步骤 3：**应弹**恢复确认（云端有真实用户内容变化）
  - 步骤 4：**不应弹**（内容哈希一致，静默采认）
- **验收状态**：
  - [x] 通过（2026-07-03 · 用户真机验收 OK）
  - 补充加固（同日）：`VaultSnapshotNormalizer` 漏剥了 #11B 新增的经代理延迟瞬态字段，
    每次经代理测速会白产生一个新 revision —— 已修（不影响本项验收结论）

---

## 5. 启动时采认在跑的隧道（VPN 开关状态，commit e1f9df6）

> 修复内容：主 App 被杀重开 / Xcode 替换安装后，App 内开关与系统 `NEVPNStatus` 对齐，
> 不再假显示「关闭」。

- **前置条件**：装有包含该修复的构建
- **操作步骤**：
  1. 开 VPN，确认连接正常，记一下连接时长
  2. 杀掉主 App（上滑移除），重新打开
  3. VPN 保持开着，用 Xcode 替换安装一个新构建（⌘R），打开 App
- **预期结果**：
  - 步骤 2：开关显示**开**，连接**时长正确**（延续原连接，不是从 0 开始）
  - 步骤 3：同样——开关显示开、时长正确
- **验收状态**：
  - [x] 通过（2026-07-03 · iPhone 14 Pro · Claude 远程实测：DEBUG 钩子开 VPN →
    显示已连接；`--terminate-existing` 杀掉重开 → 正确采认「已连接 0:01:38」+ 开关绿；
    钩子停 VPN → 「VPN 未连接」。三态截图一致。注：替换安装（步骤 3）会被 iOS
    杀掉扩展进程 → VPN 真断，重开显示关闭属**系统行为**，非本 bug）

---

## 6. Widget / Shortcuts / macOS 自动连（已实现，待真机验收）

> 实现已全部合入本分支（Widget 全家桶 + 集成点、自动化补全 ac1bfa6）。
> **一次性前置**：两个新 bundle id（`com.sbraveyoung.qingzhou.ios.widget` /
> `com.sbraveyoung.qingzhou.mac.widget`）需要 App ID + App Group + Network Extensions
> capability。Xcode 自动签名一般会代办；⌘R 首次失败时去 developer.apple.com 手动补。
>
> **2026-07-03 首轮验收打回 4 项，已修复**（详见该日 commit）：
> 1. 快捷指令搜不到「轻舟」→ AppShortcutsProvider 从 SPM 包移到 app target
>    （包内不被元数据抽取，`autoShortcuts` 为空的实锤已复验修复）；
> 2. widget / 控制中心点开关后卡「切换中」→ intent 现在**等 NEVPNStatus 稳态再返回**，
>    WidgetKit 重载落在最终状态；
> 3. widget 只有一种尺寸 → 补 systemMedium / systemLarge；
> 4. intent 全链路加 os_log：Console.app 过滤 subsystem
>    `com.sbraveyoung.qingzhou.intents` 可直接看失败原因（控制中心若再空转按此诊断）。
>
> **同日第二轮打回（App 内开关 → widget 仍卡「切换中」、各表面状态不一致），已再修**：
> - 真根因：App 内开 VPN 时 `isVPNRunning` 在**提交瞬间**翻转并刷新 widget（此刻还是
>   connecting → 显示「切换中」正确），但隧道**真正 connected 时没有任何事件再刷一次**，
>   widget 停在过渡态；`.after(15s)` 补刷真机不可靠。修法：主 App 轮询循环盯
>   **NEVPNStatus 每次真实跃迁**都触发全表面刷新（含控制中心）；intent 侧稳态后也主动
>   `WidgetRefresher.reload()`（系统只自动重载被点的 widget kind，不刷其他表面）。
> - 复测要点：App 内开/关 → 主屏、锁屏、控制中心 widget 应在几秒内全部落到最终态；
>   widget 按钮开/关 → App 内开关与其余表面同样跟上。

### 6.1 主屏小组件（iOS systemSmall）

- **操作步骤**：长按主屏 → 小组件库搜「轻舟」→ 添加 systemSmall；对照主 App 核对状态 /
  节点名 / 已连接时长；点「连接/断开」按钮；点非按钮区域；再回主 App 里开关一次 VPN
- **预期结果**：状态与主 App 一致；按钮真实启停 VPN，几秒内 widget 自刷（过渡态 15s 补刷）；
  点非按钮区域打开主 App；主 App 内开关 VPN 后 widget **立即**刷新（不等 30 分钟兜底）
- **验收状态**：
  - [x] 通过（2026-07-03 · 用户真机验收 OK）

### 6.2 iOS 锁屏小组件（accessoryCircular / Rectangular）

- **操作步骤**：锁屏长按 → 自定义 → 添加轻舟圆形 + 矩形小组件；点按
- **预期结果**：显示连接状态；点按解锁后进主 App
- **验收状态**：
  - [x] 通过（2026-07-03 · 用户真机验收 OK）

### 6.3 iOS 18 控制中心 ControlWidget

- **前置条件**：iOS 18+ 设备
- **操作步骤**：控制中心 → 添加控件 → 「轻舟 VPN」；拨动开关两个方向
- **预期结果**：开关能启停 VPN、状态正确；iOS 17 设备不应出现该控件
- **验收状态**：
  - [x] 通过（2026-07-03 · 用户真机验收 OK）

### 6.4 macOS 通知中心小组件

- **操作步骤**：通知中心（菜单栏时钟点开）→ 编辑小组件 → 添加轻舟 systemSmall；点按钮启停
- **预期结果**：状态正确；按钮真实启停 VPN
- **验收状态**：
  - [x] 通过（2026-07-03 · 用户真机验收 OK）

### 6.5 AppShortcutsProvider（快捷指令拿来即用 + Siri）

- **操作步骤**：打开「快捷指令」App → 搜「轻舟」；对 Siri 说「开启轻舟」「关闭轻舟」
- **预期结果**：开启/关闭/切换三个动作零配置可见可用；Siri 短语直接执行
- **验收状态**：
  - [x] 通过（2026-07-03 · 用户真机验收 OK）

### 6.6 GetVPNStatusIntent（自动化条件分支）

- **操作步骤**：快捷指令新建：「轻舟是否已连接」→「如果」结果为否 →「开启轻舟」；
  分别在 VPN 开 / 关两种状态下跑
- **预期结果**：返回布尔值可作条件；关闭态跑完 VPN 被拉起，开启态跑完无额外动作
- **验收状态**：
  - [x] 通过（2026-07-03 · 用户真机验收 OK）

### 6.7 macOS 打开指定 App 自动连 / 全退自动断

- **操作步骤**：
  1. 设置 → macOS 集成 → 开「打开指定 App 时自动连接」→ 添加一个测试 App（如 Safari）
  2. VPN 关闭状态下打开该 App → 观察；完全退出该 App（⌘Q）→ 观察
  3. **手动**开 VPN，再打开又退出该 App → 观察
- **预期结果**：
  - 打开触发 App → 自动连接 + toast「已随触发 App 自动连接」
  - 全部退出 → 自动断开 + toast
  - 手动开的 VPN **不因触发 App 退出被误断**（只断自动拉起的会话）
- **验收状态**：
  - [x] 通过（2026-07-03 · 用户真机验收 OK）

---

## 验收进度总览

| 区块 | 项数 | 已通过 |
|---|---|---|
| 1. #11B libXray 四项 | 4 | 4 ✅ |
| 2. 流量波形 a1 | 1 | 1 ✅ |
| 3. S2 正式关闭 | 1 | 1 ✅ |
| 4. iCloud 弹窗降噪 | 1 | 1 ✅ |
| 5. 隧道状态采认 | 1 | 1 ✅（Claude 远程实测） |
| 6. Widget/Shortcuts/自动连 | 7 | 7 ✅ |

🎉 **主清单全绿（2026-07-03）**。

**第三轮微调（2026-07-03 晚，待最终扫一眼）**：
- [ ] widget 三尺寸风格统一（曾：小=绿图标黑字、中=整体绿字；现统一为「彩色图标 + 主文本色」）
- [ ] 双延迟 chips：iOS 竖排 / macOS 恢复横排（窗口宽裕，信息密度优先）
- [ ] 新增「自动化玩法指南」页（设置 → 自动化 → 自动化玩法指南）：四个零配置动作 +
  Siri 短语 + 「打开 App 自动连」五步配方 + 条件版配方 + 各入口指引，一键跳快捷指令。
  注：自动化本身 Apple 禁止 App 代建（安全设计），引导页已是心智负担下限

> 全部通过后：更新 [ROADMAP.md](ROADMAP.md) 当前状态，进入 [APP_STORE.md](APP_STORE.md) §10 上架流程。
