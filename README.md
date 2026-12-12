# LocalLLMDemo · iOS 本地大模型（SwiftUI + llama.swift）

一个只在 iPhone 本地跑推理的最小可用 App：下载 / 导入 GGUF 模型，流式对话，断网可用。

本目录是可直接构建的完整工程源码 + 一键出包流水线。**注意：.ipa 本身必须由 macOS 上的 Xcode 产生，这份代码不能、也不可能在 Android 上的 Ubuntu 里打出 ipa。**

---

## 1. 为什么不能在这台机器上打 ipa

当前环境是 Android 手机里的 Ubuntu（proot），实测：

| 需要的东西 | 检查结果 |
| --- | --- |
| `xcodebuild` | 不存在 |
| `xcrun` / iPhoneOS SDK | 不存在 |
| `swift` / `swiftc`（Apple 版） | 不存在 |
| `codesign`（签名） | 不存在 |

Xcode 与 iOS SDK 只发布 macOS 版本，没有 Linux 版本，也没有合法的替代实现。所以「在本机打 ipa」这条路物理上不存在。

能走的路只有三条：

| 路线 | 成本 | 适合 |
| --- | --- | --- |
| **GitHub Actions 的 macOS runner（推荐）** | 公开仓库免费；私有仓库按 macOS 分钟计费（约 10 倍扣减） | 手上没有 Mac，只有手机 |
| 租一台云端 Mac（MacStadium / MacInCloud / AWS EC2 mac） | 约 ¥5–30 / 小时 | 想用 Xcode 界面调试 |
| 借一台 Mac | 0 | 有朋友有 Mac |

本目录里的 `.github/workflows/build-ipa.yml` 就是把第一条路线写好了：推上 GitHub，自动归档、打包、上传 `.ipa` 成品。

---

## 2. 用 GitHub Actions 出包（约 10 分钟）

1. 新建一个 GitHub 仓库（建议 public，免费额度不受 macOS 倍率影响）。
2. 把本目录的**全部内容**（`project.yml`、`LocalLLMDemo/`、`.github/` 都在仓库根目录）推上去：

   ```bash
   git init && git add -A && git commit -m "init"
   git branch -M main
   git remote add origin https://github.com/<你的账号>/<仓库名>.git
   git push -u origin main
   ```

3. 打开仓库的 **Actions → Build IPA**，push 时会自动触发；也可以在页面点 **Run workflow**。
4. 跑完（首次约 5–8 分钟，主要是下载 76MB 的 llama.cpp XCFramework）在 **Artifacts** 里下载 `LocalLLMDemo-unsigned-ipa`，解开就是 `LocalLLMDemo-unsigned.ipa`。

流水线做的是：

```
xcodegen generate                 # 由 project.yml 生成 LocalLLMDemo.xcodeproj
xcodebuild -resolvePackageDependencies
xcodebuild archive ... CODE_SIGNING_ALLOWED=NO
Payload/LocalLLMDemo.app → zip → LocalLLMDemo-unsigned.ipa
```

如果构建失败，日志会作为 `build-log` artifact 一起上传，把里面对应的 `error:` 行贴出来就能定位。

---

## 3. 装到 iPhone：还差一步签名

**未签名的 ipa 不能直接装进普通 iPhone。** iOS 只接受用 Apple ID 证书签过的 App。常见做法：

- **Sideloadly**（Windows / macOS 都可）：连上 iPhone → 拖入 ipa → 填 Apple ID → 开始，工具会用你的免费证书重签并安装。
- **AltStore / SideStore**：装在 iPhone 上，通过 Wi-Fi 定期续签。
- 免费 Apple ID 的限制：证书 **7 天**过期、同时最多 3 个自签 App、需要每 7 天续签一次。付费开发者账号（$99/年）可 1 年有效。
- 越狱设备或 **TrollStore**（仅部分 iOS 版本）可以免签安装，但受系统版本限制。

也就是说完整链路是：

```
GitHub Actions（macOS，出未签名 ipa） → Sideloadly（用你的 Apple ID 重签） → iPhone
```

如果只想要「能跑起来的 ipa」，这条链路之外没有捷径；这也是为什么必须有一台能跑 macOS 的机器（借的、租的、或云上的）参与。

---

## 4. 工程结构

```
.
├── project.yml                     # XcodeGen 工程描述（真正生成 .xcodeproj 的源头）
├── ExportOptions.plist             # 已签名导出用
├── LocalLLMDemo/
│   ├── App/LocalLLMDemoApp.swift
│   ├── App/Info.plist
│   ├── Inference/LlamaEngine.swift # llama.cpp 封装：加载、chat template、采样、流式输出
│   ├── Download/
│   │   ├── HFModelDownloadManager.swift  # 断点续传 + GGUF 头校验 + SHA-256 校验
│   │   └── ModelCatalog.swift            # 可选模型清单
│   ├── ViewModels/ChatDemoViewModel.swift
│   └── Views/{ContentView,ChatDemoView,ModelDownloadView}.swift
├── scripts/build-unsigned-ipa.sh   # 本地 Mac 出未签名 ipa
├── scripts/build-signed-ipa.sh     # 本地 Mac 出已签名 ipa
└── .github/workflows/build-ipa.yml # CI 出包
```

依赖：`https://github.com/mattt/llama.swift`，**锁定 `exactVersion: 3.1.1`**（对应 llama.cpp v1.1.1 / b12977 的官方 XCFramework，iOS 16.4+，仅真机 arm64，无模拟器切片）。

---

## 记忆（自动抽取 + 自动检索）

不需要填表，也不用点「记住」：

1. **自动抽取**：每轮回答结束后，用同一个模型从最近 6 条消息里抽「关于用户的事实」。抽出来先过两道闸——和用户原话没有任何字符交集就丢掉（压住小模型的编造），和已有记忆相似度 ≥ 0.55 也算重复丢掉。
2. **自动检索**：下一轮生成前，按「这轮用户说的话」与每条记忆的字符二元组 Dice 相似度排序，只挑 ≥ 0.08 的前 5 条注入；钉住的条目固定注入（最多 2 条）。不相关就不注入——0.5B 很容易被无关记忆带偏。
3. **全部本地**：`Documents/memories.json`，上限 80 条 / 每条 80 字；淘汰时先丢最旧的未钉住条目。
4. **可干预**：记忆页能钉住、关单条、删、关掉整个自动记忆；对话页长按消息还能手动补一条（标记为「手动」）。

这不是「学习」：权重没变，删掉记忆就回到初始行为。真正的个性化（LoRA）需要电脑训练适配器再加载。

## 联网与知识库（RAG）

一轮提问的完整链路：

1. **判断** — 问题里有「今天 / 最新 / 价格 / 谁…」就先联网；回答结束后如果模型说「我不知道 / 无法获取最新信息」，再跑一次（每次提问最多重试一次，防死循环）。输入框旁的小地球可手动强制。
2. **搜索** — Bing RSS（免 Key）或 Serper（需 Key），取前 3 个链接。
3. **读取正文** — 抓 HTML，剥掉 script/style/注释和标签、解 HTML 实体，GB18030 也能解码。读不到正文就退回搜索摘要。
4. **入库** — 正文按 200 字一段（重叠 40 字）切块，存 `Documents/knowledge.json`；同一 URL 重抓替换旧内容，上限 400 段。
5. **检索** — 字符二元组分词 + BM25，取最相关的 3 段，单一来源最多 2 段（保证多样性）。
6. **生成** — 资料拼进 system prompt（≤ 640 字），明确要求「资料里没有就说不知道」；回复下方列出参考链接。

为什么不用向量检索：0.5B 的 embedding 质量差，还要再占一份内存和一次前向；几百段规模上 BM25 反而更稳更快。

隐私：联网时问题会发给搜索引擎、正文来自网站；模型推理与知识库仍只在本机。默认关闭，在「设置」里打开。

## 5. 相对原始交接文档做的修改

原文档里的骨架跑不起来，主要问题与处理：

**推理（关键）**

- 原 `streamResponse` 是假的：`TODO` + 固定吐 4 段字符串。已替换为真实的 tokenize → 批量 decode → 采样链（重复惩罚 / top-k / top-p / 温度 / dist）→ 逐 token 解码。
- prompt 不再手写 `"User: …"`，改用模型自带 chat template（`llama_model_chat_template` + `llama_chat_apply_template`），模型没带模板时退回 ChatML 风格。
- 按 UTF-8 字节累积解码（一个 token 可能是半个汉字，直接 `String(decoding:)` 会出替换字符）。
- 上下文溢出处理：prompt 超长时从前面截断并保留 BOS；生成到 `n_ctx` 边界主动停止。
- 加了模型加载前的内存粗筛（文件大小 > 物理内存 60% 直接拒绝），以及加载后的一次小 batch 预热 + 清 KV 缓存。
- 取消：`AsyncThrowingStream.onTermination` → 取消标记，采样循环每个 token 检查一次。

**下载**

- 原代码在 `didFinishDownloadingTo` 里把临时文件搬运动作放进了 `Task { @MainActor }`。URLSession 在代理方法返回后就会删掉那个临时文件，所以这是个必然偶发的「保存模型文件失败」。现在搬移在代理回调里同步完成，只把结果投回主线程。
- SHA-256 校验原来是空的（`_ = expectedHash`），现在是分块增量计算（4MB/块，不会把 1GB 模型读进内存），不匹配就删文件并报错。
- GGUF 魔数校验、磁盘空间预检查、速度平滑与剩余时间、后台切换自动暂停都接上了。
- URLSession 代理拆成独立的 `DownloadDelegateProxy`，避免 `@MainActor` 类和代理回调的隔离冲突。

**UI**

- `ToolbarItem(placement: .topBarLeading/.topBarTrailing)` 和 `Button("标题", systemImage:)` 都是 **iOS 17 才有的 API**，而依赖要求 iOS 16.4+，已换成 `navigationBarLeading/.navigationBarTrailing` 与 `Label` 形式。
- 下载页与对话页拆成 Tab；加了模型选择、剩余空间、清空对话、卸载模型。
- 上次用过的模型记在 `UserDefaults`，冷启动自动加载。

---

## 6. 版本与弃用说明

llama.cpp 在 b12977（llama.swift 3.1.1）里已经把 `llama_batch_init` / `llama_batch_free` / `llama_decode` 标记为弃用，替代品是 `llama_batch_ext_*` + `llama_process`。本工程**故意继续用旧的 batch API**：它是上游 README 示例与测试覆盖的路径，行为明确；新 API 的语义（位置、seq 管理）在上游还没稳定。代价只是编译时的 3 条 deprecation 警告。

因此 `project.yml` 里对依赖用了 `exactVersion: 3.1.1`。如果以后升级 llama.swift，需要同时把 `fillBatch` / `llama_decode` 换成新 API，否则可能编译不过。

---

## 7. 已知限制

- **仅真机**：上游 XCFramework 不提供 iOS 模拟器切片，`iOS Simulator` 构建必失败，这跟工程配置无关。
- 未做后台 `URLSession`（`background` configuration）下载：切到后台会暂停并保留 resume data，回来可续传，但不是系统级后台传输。
- 对话历史只按字节预算粗截断，没有做真正的 sliding window / KV cache 复用，长对话会逐步变慢。
- iOS 层（SwiftUI）代码**没有在本机编译验证过**（这台机器没有 SwiftUI / Xcode）；推理层与下载层的 Swift 代码已用真实 `llama.h` 做过交叉类型检查。
- 首次构建需要联网拉 SPM 依赖；Xcode 16 / macOS 15 runner 上才能解析 `swift-tools-version: 6.0` 的包清单。
