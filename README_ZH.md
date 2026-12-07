# LeafClear PDF

[English](README.md) | 中文

**LeafClear PDF** 是一款专为 macOS 打造的扫描书籍与 PDF 处理桌面应用，零第三方运行时依赖，适合古籍、扫描书、学术 PDF 的清晰化、瘦身、目录整理与原图提取。

## 主要功能

### 1. 扫描优化
面向扫描版书籍与文档的一站式处理工作台，支持多文档切换、实时预览、原图对比与 40 步撤销/重做。

- **页面调节**：支持自动色阶 / 对比度 / 亮度矫正、自动纠偏旋转、去除黑边、自由裁切，以及支持 4 顶点任意拖拽的图文混排插图保护区（内置 CoreML ANE 版面识别自动框选插图）。
- **参数调节**：支持黑白 / 灰度 / 原色三种模式（打开新书默认首页原色、正文黑白）、智能预设、Otsu / 固定 / 自适应阈值、放大重采样、细节增强、锐化、平滑与降噪。
- **IA 掩膜模式**：专为 Internet Archive（互联网档案馆）等 MRC 多层掩膜扫描书设计。打开文档时自动识别（也可按 `⌘I` 手动切换），黑白正文页直接提取 PDF 内嵌的 1-bit 文字掩膜并按原生 JBIG2 无损直通，跳过全页重渲染与二次二值化——字迹锐利无损、数百页极速导出；同时仍支持反相、裁切与彩页独立缩放平滑。
- **批量应用与导出**：支持按页码范围或侧栏多选批量应用页面调节、参数或全部设置；导出支持 JBIG2 无损 / 有损、CCITT G4、JPEG 质量调节、统一页宽、保留书签，以及 Vision ANE 中英文 OCR（内嵌可搜索文字层或导出纯文本 `.txt`）。

### 2. 书签编辑
独立的 PDF 目录编辑器，导出时无损写入书签而不重新压缩页面。

- **所见即所得编辑**：支持单选与多选鼠标拖拽调整顺序（自动联动子树）、`Shift` / `⌘` 多选、`Tab` / `⇧Tab` 调整层级、单击已选项或双击原位编辑标题与页码、批量页码偏移以及剪贴板剪切/复制/粘贴。
- **文本书签导入导出**：内置左右分栏文本编辑器，实时预览层级解析结果，支持 `Tab` 或 2 空格缩进、拖入 `.txt`、追加或替换导入，以及 JSON 导出。

### 3. 结构优化
面向已有扫描 PDF 的快速无损瘦身与阅读规范化工具：先在后台暂存优化并展示体积缩减率与逐页日志，确认后再保存导出。

- 支持原生 JPEG 与 1-bit 单色图片流直通（不二次重采样像素），可选 JBIG2 无损/有损或 CCITT G4 编码、轻度降噪、统一页面宽度与保留书签。
- 自动写入 `/OneColumn` 连续单页与 `/FitH` 适应页宽阅读视图规范，导出支持中途安全停止并保留已完成页面。

### 4. 图片提取
无损提取 PDF 内嵌原图（JPG / JP2 / PNG / 1-bit 单色图），递归解析页面、Form XObject 与各类遮罩。

- 支持按最小边长过滤小图标，扫描后可按格式标签即时筛选并采用视口懒加载浏览。
- 支持自由勾选单图另存、批量导出到文件夹或一键打包为 ZIP。

## 常用快捷键

| 快捷键 | 功能 |
| :--- | :--- |
| `⌘1` – `⌘4` | 切换 扫描优化 / 书签编辑 / 结构优化 / 图片提取 |
| `⌘⌥←` / `⌘⌥→`、`⌘⇧[` / `⌘⇧]` | 切换上一个 / 下一个已打开的文档 |
| `⌘O` / `⌘E` | 打开 PDF / 导出当前工作区结果 |
| `⌘Z` / `⌘⇧Z` | 撤销 / 重做 |
| 按住 `Space` | 扫描画布即时对比原图 |
| `←` `→` / `⌘+` `⌘-` `⌘0` | 翻页 / 画布缩放与复位 |
| `Tab` / `⇧Tab` | 书签增加 / 减少缩进（含子树） |
| `⌘X` / `⌘C` / `⌘V` / `Delete` | 书签剪切 / 复制 / 粘贴 / 删除 |

## 从源码构建

需要 macOS 与 Xcode Command Line Tools（Swift 编译器与 Clang）。

```bash
bash build.sh            # 编译并签名生成 build/LeafClear PDF.app
bash App/pack_icon.sh    # （可选）重新生成应用图标 AppIcon.icns
bash Tests/test.sh       # 运行 23 项原生引擎测试
bash Tests/test.sh --gui # 运行全部引擎测试 + 18 项原生界面回归测试
```

## 项目结构

```text
LeafClear PDF/
├── App/          # AppKit 桌面界面层与状态管理
├── Engine/       # PDF 解析/写入、版面与 OCR、Metal 加速及 NativeCore 多核 C 内核
├── Tests/        # 引擎回归测试与界面测试脚本
└── build.sh      # 一键编译与代码签名脚本
```

## 版面识别模型

可选的 **PP-DocLayoutV3** CoreML 版面识别模型不托管在本仓库，而是直接从 Hugging Face（[`hugging-mac/pp-doclayout-v3-coreml`](https://huggingface.co/hugging-mac/pp-doclayout-v3-coreml)，Apache 2.0）下载。在右上角配置菜单或 **LeafClear PDF → 模型管理…（`⌘,`）** 中即可一键下载、手动导入（`.mlmodelc` / `.mlpackage` / `.zip`）、定位或移除模型（存储于 `~/Library/Application Support/LeafClear PDF/Models/`）。未安装时会自动回退到内置传统检测算法。

## 开源许可与第三方致谢

- 本项目采用 [GNU General Public License v3.0](LICENSE) 开源协议。
- 可选版面识别模型直接从 [hugging-mac/pp-doclayout-v3-coreml](https://huggingface.co/hugging-mac/pp-doclayout-v3-coreml) 下载（基于 PaddlePaddle 开源的 [PP-DocLayoutV3](https://huggingface.co/PaddlePaddle/PP-DocLayoutV3) 转换，采用 **Apache License 2.0** 协议）。

## 支持与赞助

如果这个项目对你有帮助，欢迎通过 [Buy Me a Coffee](https://buymeacoffee.com/akira304moto) 请作者喝杯咖啡。
