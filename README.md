# AI Usage Bar

Mac 菜单栏小工具：**Claude 和 Codex 的订阅额度用了多少，抬头就能看到。**

开源免费，没有第三方依赖。它只读你电脑上已有的登录信息，只向 Anthropic 和 OpenAI 自己的服务器查用量。读什么、发到哪，[下面写得很清楚](#先说清楚它读什么发到哪)。

![菜单示意图](assets/menu.png)

（图里的数字是编的示例，不是谁的真实用量。）

## 它解决什么问题

- 用 Claude Code 或 Codex 干到一半，突然提示额度用完，要等几个小时。事先不知道还剩多少。
- 想看用量，要在工具里输命令，或者打开网页翻设置。Claude 和 Codex 还在两个不同的地方。
- 两个工具都有「5 小时」和「每周」两种限额，各自的重置时间不一样，记不住。

## 它做什么

- **菜单栏上每个工具一个小圆环**，中间的数字是本周额度已用的百分比。不到 70% 是绿色，70% 以上橙色，90% 以上红色。
- **点开看明细**：5 小时额度、本周额度、单个模型的本周额度，每一项还有多久重置。
- **只装了一个也能用**。只有 Claude Code 就只显示 Claude，只有 Codex 就只显示 Codex。
- **你用工具时它才去查**。你用完 Claude Code 或 Codex 大约 20 秒后刷新一次，平时 30 分钟一次，其余时间在睡觉。
- 可选：用量到 80% 和 95% 时发通知（默认关）。
- 菜单语言跟随系统，中文系统显示中文，其他显示英文。

## 需要什么

- macOS 13 或更高。Apple 芯片和 Intel 都可以编译（只在 macOS 27 的 Apple 芯片 Mac 上实际跑过）。
- 下面两个至少有一个：
  - **Claude Code**，并且是用 Claude 订阅账号（Pro / Max）登录的。
  - **Codex**，并且是用 ChatGPT 账号登录的。
- 用 API key 按量付费的账号没有「订阅额度」，这个工具帮不上忙。

## 先说清楚：它读什么、发到哪

这个工具要用到你的登录信息，所以这一节请读完再装。

| | 读本机的什么 | 发到哪里 |
|---|---|---|
| Claude | 钥匙串里名叫 `Claude Code-credentials` 的那一项（Claude Code 登录时存的）。只用里面的访问令牌 | 只发给 `api.anthropic.com`（Anthropic 自己的服务器） |
| Codex | 文件 `~/.codex/auth.json`（Codex 登录时存的）。只用里面的访问令牌和账号 ID | 只发给 `chatgpt.com`（OpenAI 自己的服务器） |
| Codex 备用 | 登录过期或查询失败时，读 `~/.codex/sessions` 里最新一个会话文件的最后 256 KB，找 Codex 自己记下的额度数字 | 不发到任何地方 |
| 判断你有没有在用 | `~/.claude/projects` 和 `~/.codex/sessions` 两个文件夹有没有变动。只看"有变动"，不读里面的对话 | 不发到任何地方 |

**它保证不做的事：**

- **只读，不改。** 不写入、不续期、不替换、不删除 Claude Code 或 Codex 的登录。程序里唯一用到的钥匙串功能是"查找并读取"，没有任何写入钥匙串的代码。`tests/run.sh` 每次都会检查这一点。
- **登录过期了不会自己去续。** 很多同类工具会拿"续期令牌"去换新的登录。这样做有可能让 Claude Code 自己手里的那份失效，把你登出。所以这个工具不这么做：过期了就显示「打开一次 Claude Code 就会恢复」，等 Claude Code 自己续好，它再接着读。
- **只连上面两个地址。** 程序里写死了只允许这两个地址，遇到跳转一律不跟。没有统计、没有上报、没有自动更新检查。
- **令牌不落盘。** 访问令牌只在内存里用，不写进文件、不写进日志。

**它在你电脑上存的东西**（都不含令牌）：

- `~/Library/Application Support/io.github.wakeupjeff-ai.ai-usage-bar/state.json`：上一次查到的用量数字，重启后先显示它。
- `~/Library/Logs/ai-usage-bar.log`：日志，超过 512 KB 自动清空重来。
- 几个开关（显示哪个工具、是否通知、是否看过第一次的说明）。

**这些不是官方公开的接口。** 上面两个查询地址是 Claude Code 和 Codex 自己内部用的，两家公司没有公开文档，也没有承诺不变。它们随时可能改掉或关掉，到时候这个工具就会显示错误，直到有人更新。查询 Claude 时，请求的格式和 Claude Code 自己发的一样（包括自称 `claude-code`）。这种用法是否符合两家的使用条款，我没有找到明确的说法；介意的话请不要用。

**第一次启动，macOS 会弹一个钥匙串的窗口。** 内容大致是「"AI Usage Bar" 想要使用你储存在钥匙串 "Claude Code-credentials" 中的机密信息」。这是因为 Claude 的登录存在钥匙串里，别的 App 要读，系统必须先问你。

- 输入这台 Mac 的登录密码，点「**始终允许**」：以后不再问。
- 点「允许」：只管这一次，下次它需要重新读取时还会再问。
- 点「拒绝」：看不到 Claude 的用量，Codex 不受影响。它不会反复弹窗烦你；想重新授权就点菜单里的「立即刷新」。
- 在弹这个窗口之前，App 自己会先显示一段说明，你可以在那里直接退出。

**它和 Anthropic、OpenAI 没有任何关系**，不是官方工具，也没有得到它们的认可。Claude 和 Codex 是各自公司的商标。

不放心就看代码：全部在 `Sources/` 里，一共 11 个文件。和登录有关的只有 `Keychain.swift`、`ClaudeProvider.swift`、`CodexProvider.swift` 三个，联网只在 `Core.swift` 的 `HTTP` 那一段。

## 安装

三种办法，选一种。

### 办法一：让 AI 帮你装（最省事）

把下面这句话贴给 Claude Code、Codex 或别的能操作终端的 AI：

```text
帮我安装这个 Mac 小工具：https://github.com/WakeUpJeff-AI/mac-ai-usage-bar 。先读它的 README（特别是"它读什么、发到哪"那一节，把要点告诉我），然后克隆仓库、运行 ./install.sh。装好后告诉我第一次启动会看到哪两个窗口、各自该怎么点。
```

### 办法二：自己编译（一条命令）

在自己电脑上编出来的 App 不会被系统拦。打开「终端」，贴这一行：

```bash
git clone https://github.com/WakeUpJeff-AI/mac-ai-usage-bar.git && cd mac-ai-usage-bar && ./install.sh
```

它会编译、装到 `~/Applications`（你的个人「应用程序」文件夹）并启动。不下载任何别的东西。

如果提示找不到 `swiftc` 或 `git`，先运行一次 `xcode-select --install`，装好苹果的命令行工具再试。不需要装 Xcode。

### 办法三：下载现成的安装包

1. 到本仓库的 [Releases](https://github.com/WakeUpJeff-AI/mac-ai-usage-bar/releases) 页面下载 `AI-Usage-Bar.zip`。
2. 解压，把 `AI Usage Bar.app` 拖进「应用程序」。
3. 第一次打开会被系统拦住，因为这个 App 没有花钱买苹果的开发者签名。放行办法：
   - 双击打开，看到"无法打开"的提示后点「完成」。
   - 打开「系统设置」→「隐私与安全性」，往下滑，找到关于 AI Usage Bar 的提示，点「仍要打开」。
   - 再确认一次。以后就不会再问了。

   熟悉终端的话也可以用一条命令放行：

   ```bash
   xattr -dr com.apple.quarantine "/Applications/AI Usage Bar.app"
   ```

这个工具会读你的登录信息，所以更推荐办法二：先看代码，再自己编。

## 怎么用

1. 启动后先看到一段说明（它读什么、发到哪）。点「开始」。
2. macOS 弹出钥匙串窗口。输入 Mac 登录密码，点「始终允许」。（只装了 Codex 的话没有这一步。）
3. 菜单栏出现小圆环。`CL` 是 Claude，`CX` 是 Codex，中间的数字是本周已用的百分比。
4. 点圆环看明细。

菜单里的其他选项：

- 「立即刷新」：马上重新查一次。
- 「显示 Claude」「显示 Codex」：取消勾选后，它就不再读那个工具的登录，也不再查它。
- 「用量到 80% 和 95% 时通知我」：默认关。打开时系统会问一次是否允许通知。
- 「登录时打开」：开机自动启动。
- 「打开日志」：出问题时看这里。

## 常见问题

**Claude 那一行显示「登录过期了。打开一次 Claude Code 就会恢复」。**
正常。Claude Code 的登录隔一段时间会过期，要它自己续，这个工具不会替它续（原因见上面）。打开 Claude Code 随便用一下，过一会儿这里就恢复了。过期期间它继续显示上一次查到的数字和查到的时间。

**我只用 Claude 的网页版或桌面 App，不用 Claude Code，能用吗？**
不太行。它靠 Claude Code 存在本机的登录来查。很久没开 Claude Code，登录过期了，它就查不到新数字。

**钥匙串的窗口又弹出来了。**
这几种情况会再问：当时点的是「允许」而不是「始终允许」；你重新编译或更新了这个 App（系统把它当成一个新的 App）；Claude Code 重新登录后也可能再问。再点一次「始终允许」就好。

**圆环里是「–」或「!」。**
「–」是还没有数字，「!」是出错了。点开菜单，橙色那一行写着原因。

**Codex 那一行写着「来自本机 Codex 日志」。**
Codex 的登录过期了或者查询没成功，这时显示的是 Codex 上次运行时自己记在本机的数字，标题里的时间是那条记录的时间。运行一次 Codex，登录会自己更新。

**显示「被服务器限流了」。**
查得太频繁，服务器让等一会儿。它会按服务器给的时间等，没给就等 5 分钟，再不行 10、20、40、60 分钟。期间继续显示上一次的数字。不要一直点「立即刷新」。

**它会不会把我从 Claude Code 或 Codex 里登出？**
它不写入、不续期任何登录，只读。按代码逻辑不会。但它用的是非公开接口，官方哪天改了规则，我没办法保证。

**耗电吗？会不会拖慢电脑？**
平时不运行任何东西，在等系统通知。用假数据模式实测：启动后 3 分钟一共用了 0.12 秒 CPU，内存约 17 MB，空闲时 30 秒里被唤醒 3 次。真实使用时每次刷新多一到两个很小的网络请求。

**录屏或截图时不想露出真实用量。**
用演示模式，显示的是编的数字，不读登录、不联网：

```bash
"$HOME/Applications/AI Usage Bar.app/Contents/MacOS/ai-usage-bar" --demo
```

**数字和官方页面上的不一样。**
它显示的就是服务器返回的数字，最多晚几分钟。菜单每一组标题里写着是多久前查到的。

**需要给它什么系统权限吗？**
只有上面说的钥匙串授权。打开通知的话再加一个通知权限。不需要辅助功能、屏幕录制、完全磁盘访问。

## 卸载

```bash
./uninstall.sh
```

它会退出并删除 App、它的设置、保存的数字和日志。如果你开过「登录时打开」，先在菜单里关掉。它从没改过 Claude Code 和 Codex 的任何东西，所以那边不需要恢复什么。

想顺便收回钥匙串授权：打开「钥匙串访问」App，搜 `Claude Code-credentials`，双击 →「访问控制」，把 AI Usage Bar 从列表里删掉。不删也没关系，App 删掉以后那一条就没用了。

没有仓库文件的话，手动做也一样：退出 App，把 `AI Usage Bar.app` 拖进废纸篓。

## 它是怎么工作的

- **查用量**：拿 Claude Code / Codex 已有的访问令牌，各发一个只读的查询请求，把返回的百分比和重置时间画出来。
- **什么时候查**：
  1. 你用了工具之后。它让系统在 `~/.claude/projects` 和 `~/.codex/sessions` 有变动时通知它（系统每 10 秒汇总通知一次）。收到后约 20 秒去查，同一个工具最多 2 分钟查一次。
  2. 你点开菜单，而且数字是 3 分钟以前的。
  3. 其余时间每 30 分钟一次。
  4. 被限流时按服务器说的时间等。
- **省资源**：数字没变就不重画菜单栏；定时器允许系统合并唤醒；读 Codex 日志只读文件末尾；日志文件有大小上限；不启动任何别的程序。
- **文件**：`Sources/ClaudeProvider.swift` 和 `CodexProvider.swift` 是两个工具各自的读取和解析；`Store.swift` 决定什么时候查；`Keychain.swift` 是只读的钥匙串访问；`Core.swift` 里的 `HTTP` 限制了只能连哪两个地址。

### 自己验证

```bash
tests/run.sh
```

它用编的登录和编的服务器回答跑 220 多项检查，不碰你的钥匙串、不联网、不读写你真实的文件夹。检查内容包括：令牌只发给对应的那一个地址；续期令牌从不发出；登录过期时一个请求都不发；别的地址和跳转都被拦住；整个过程没有在 `.claude`、`.codex` 里新建或改动任何文件；程序里没有写钥匙串的代码。

想看各种状态长什么样（编的数字，输出一张图）：

```bash
"build/AI Usage Bar.app/Contents/MacOS/ai-usage-bar" --preview /tmp/menu.png --scenario expired
```

`--scenario` 可以是 `normal`、`high`、`claude-only`、`codex-only`、`expired`、`ratelimited`、`loading`、`none`。

## 已知限制

- 用的是非公开接口，随时可能失效。失效后需要更新代码。
- Claude 的登录过期后，要等你打开一次 Claude Code 才能恢复。
- 只支持 Claude Code 存在钥匙串（或 `~/.claude/.credentials.json`）里的登录，和 Codex 存在 `~/.codex/auth.json` 里的登录。改过 `CLAUDE_CONFIG_DIR`、`CODEX_HOME`，或者让 Codex 把登录存进钥匙串的，它找不到。
- 菜单栏的圆环显示的是「本周」额度。5 小时额度要点开看。
- 没有苹果开发者签名，所以下载的安装包第一次打开要手动放行，每次更新后钥匙串会再问一次。
- 只在 macOS 27、Apple 芯片的 Mac 上实际跑过。Intel 版能编译出来，但没有在 Intel Mac 上运行过；macOS 13 到 26 没有逐个验证。遇到问题请提 issue。

## 许可证

[MIT](LICENSE)。随便用，随便改。

---

**English in one line:** a tiny macOS menu bar app that shows how much of your Claude and Codex subscription limits you have used, by reading (never changing) the logins Claude Code and Codex already keep on your Mac and asking only api.anthropic.com and chatgpt.com. Unofficial, not affiliated with Anthropic or OpenAI. Build with `./install.sh`. MIT licensed.
