# WebCross Pocket 构建

## iOS 真机调试

在 Xcode 的 **Settings → Accounts** 登录 Apple 账户。将 `app/tool/webcross/config/ios_signing.example.json` 复制为同目录的 `ios_signing.local.json`，填写自己的 Apple Team ID。Team 只需配置一次，本地文件由 Git 忽略。

在仓库根目录运行 `./app/tool/webcross/dev/prepare-ios.sh`。脚本将新工程生成到 `.webcross-build/project`，在临时项目的 `Runner`、`ShareExtension` 和 `CompanionWidget` 的 Debug 配置中应用 Team 和自动签名，获取 Flutter 依赖，再打开 Xcode 工作区。选择 iPhone 后运行 Runner。首次使用该设备或 Bundle ID 时，Xcode 可能需要准备开发证书和描述文件。

只准备工程可运行 `./app/tool/webcross/dev/prepare-ios.sh --prepare-only`。签名配置缺失或无效，或目标结构校验失败时，脚本会报错并保留之前的工程。成功准备会替换旧副本，个人签名设置来自原目录的本地 JSON。请在重新准备前结束正在运行的调试会话。

### 从原项目窗口运行

1. 在 Android Studio 打开源码的 `app` 目录。共享启动项由 Shell Script 插件执行，首次运行可以直接生成临时工程。
2. 选中 **dev** 或 **Pocket iOS Debug** 后点运行。脚本探测本地服务、应用包名和签名，再从生成的工程启动 Flutter。连接多台设备时，在终端选择目标设备。**prod** 使用生产服务配置，跳过本地服务探测，也使用本地 iOS Debug 签名。
3. 修改源码后，在启动终端按 `q` 结束 Flutter，再重新运行。需要断点调试时，用 **Flutter Attach** 连接运行中的应用。热重载读取临时工程的源码。

## 构建入口

生产账号和信令入口从 `config_prod.json` 注入。全球区构建使用自己的 `WEBCROSS_ACCOUNT_URL`，单入口部署省略 `WEBCROSS_ACCOUNT_DIRECT_URL`。

直接打开 `.webcross-build/project/app` 时，生成的 **dev** 和 **prod** 是 Flutter 配置，从已有副本直接启动。请先结束该窗口的调试会话，再从源码窗口重新生成副本。

开发启动前会探测本机局域网 IPv4，访问 `/api/v1/health`，并更新源码的 `app/tool/webcross/config/config_dev.json`。临时工程通过符号链接使用同一份配置。请先启动本地账号服务，默认端口为 `9310`。多网卡或非默认端口可设置 `WEBCROSS_DEV_LAN_IP` 或 `WEBCROSS_DEV_ACCOUNT_PORT`。健康检查失败时会保留原配置并停止启动。

也可以在仓库根目录执行 `./app/tool/webcross/dev/run-pocket.sh dev`。脚本接受额外 Flutter 参数，可用 `-d` 指定设备。

在仓库根目录执行以下命令。脚本复制当前工作树中的源文件，在临时工程应用 `cn.webcrossai.pocket`，然后调用原有构建脚本。

| 平台 | 构建入口 |
| --- | --- |
| 安卓 | `python3 app/tool/webcross/build/with-app-id.py -- bash tooling/build-apk.sh -- --dart-define-from-file=tool/webcross/config/config_prod.json` |
| iOS | `python3 app/tool/webcross/build/with-app-id.py -- bash -c 'cd app && bash ../tooling/ios/build.sh --release --dart-define-from-file=tool/webcross/config/config_prod.json'` |
| 鸿蒙 | `python3 app/tool/webcross/build/with-app-id.py -- bash tooling/ohos/build-hap.sh --release --distribution store` |

构建输出保存在脚本打印的临时目录中。安卓并行测试包在 `--` 前追加 `--side`，使用 `cn.webcrossai.pocket.test`。iOS 签名归档使用临时工程的 `Runner.xcworkspace` 和现有 Runner scheme。

`python3 app/tool/webcross/build/with-app-id.py` 只准备工程并输出目录。可在该目录的 `app` 下运行 `flutter pub get`、`flutter run`，也可打开其中的 Xcode 工程。直接在原工作树构建时使用上游应用标识。

脚本按文件类型扫描源码和配置，根据旧标识的完整值及应用标识字段处理引用。新增或移动的文件使用同一套规则。安卓源码命名空间、原生类名、跨端方法通道和链接协议沿用原标识。

更新上游后，可以只准备临时工程，查看 `webcross-app-id.json` 中实际转换的文件。

iOS 调试和正式构建共用品牌注入。系统启动屏和 Flutter 首帧使用同一个支持深浅色的 `LaunchImage`，注入记录见临时工程中的 `webcross-brand.json`。

临时工程准备时会给 iOS、安卓、鸿蒙和 Flutter 界面注入统一名称 `WebCross`，安卓并行测试包显示 `WebCross 测试`。名称来源是 `build/app_name.py`。本地化输入在临时工程内合并，Flutter 构建时生成对应的 Dart 文案。使用同一应用标识升级后，可在 iPhone 桌面、应用设置和开发者信任页核对显示名称。
