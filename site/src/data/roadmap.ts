export type RoadmapStatus = 0 | 1 | 2 | 3;
export type RoadmapPlatform = "shared" | "mac" | "ios";

export interface RoadmapItem {
  title: string;
  /** 0 = 已完成, 1 = 开发中, 2 = 计划中, 3 = 待优化 */
  status: RoadmapStatus;
  platform: RoadmapPlatform;
  ver?: string;
}

export interface RoadmapSubgroup {
  title: string;
  items: RoadmapItem[];
}

export interface RoadmapModule {
  id: string;
  title: string;
  groups: RoadmapSubgroup[];
}

export const ROADMAP_MODULES: RoadmapModule[] = [
  {
    id: "library-ui",
    title: "书架与全平台视觉体系",
    groups: [
      {
        title: "书架画廊与作品详情",
        items: [
          { title: "Cinema Gallery 影院级画廊首页与编辑部精装书架网格", status: 0, platform: "shared", ver: "v2.2" },
          { title: "macOS 27 与 iOS / iPadOS 26 全量原生 Liquid Glass 控件与字号统一", status: 0, platform: "shared", ver: "v2.4" },
          { title: "自定义书架分类管理、多条件筛选与章节列表/网格排序持久化", status: 0, platform: "shared", ver: "v2.2.9" },
          { title: "详情页 og:image 封面自动兜底修复、同步后封面刷新与手动换封", status: 0, platform: "shared", ver: "v2.4.3" },
          { title: "移除本地收藏时自动保护阅读历史与已读进度不被误删", status: 0, platform: "shared", ver: "v2.4.1" },
          { title: "桌面与锁屏小组件（最近续读封面与追更提醒 Widget）", status: 2, platform: "shared" },
        ],
      },
      {
        title: "多端自适应导航与系统集成",
        items: [
          { title: "iPhone 独立悬浮搜索球（Search Orb）、双击唤起键盘与触觉反馈", status: 0, platform: "ios", ver: "v2.2.7" },
          { title: "iPadOS 自适应分栏导航与偶数多列画廊排版", status: 0, platform: "ios", ver: "v2.2.6" },
          { title: "macOS 原生设置窗口、Finder 拖拽导入、Deep Link 与外观联动", status: 0, platform: "mac", ver: "v2.8.0" },
          { title: "Spotlight 系统级本地书库检索集成", status: 2, platform: "shared" },
        ],
      },
    ],
  },
  {
    id: "manga-reader",
    title: "漫画阅读器",
    groups: [
      {
        title: "排版与翻页引擎",
        items: [
          { title: "单页、双页跨页自动拼合（日式右开 / 左开）与卷轴条漫模式", status: 0, platform: "shared" },
          { title: "拟真纸张卷曲翻页（Page Curl / Paper Fold）与边缘轻扫手势关闭", status: 0, platform: "shared", ver: "v2.2.7" },
          { title: "macOS 沉浸式全屏阅读器、Swift 6 同步滚轮翻页与键盘快捷键控制", status: 0, platform: "mac", ver: "v2.6.2" },
          { title: "双端漫画单页书签标记与跨章续读页码秒级恢复", status: 0, platform: "shared", ver: "v2.4.0" },
          { title: "前后章无缝衔接过渡与并发图片预加载器生命周期加固", status: 0, platform: "shared", ver: "v2.5.1" },
          { title: "条漫无极自动滚动速率曲线调节与外接手柄按键映射", status: 2, platform: "shared" },
        ],
      },
      {
        title: "实时图像增强与画质工具",
        items: [
          { title: "实时自动裁白边、对比度与锐化增强（支持全局默认与单作品独立配置）", status: 0, platform: "shared", ver: "v1.15" },
          { title: "单页独立旋转矫正与高倍率双指 / 触控板缩放检视", status: 0, platform: "shared" },
          { title: "原图无损导出（不覆盖增强滤镜）与高清封面查看器", status: 0, platform: "shared" },
          { title: "基于 Apple Neural Engine 的本地 CoreML 漫画超分辨率放大（实验性）", status: 2, platform: "shared" },
        ],
      },
    ],
  },
  {
    id: "novel-reader",
    title: "轻小说阅读器",
    groups: [
      {
        title: "文字版式与阅读定制",
        items: [
          { title: "原生轻小说分页切片排版引擎与 iPad 双栏书籍版式", status: 0, platform: "shared", ver: "v1.11" },
          { title: "自定义字体包导入、字号、行高、段间距与护眼主题配色", status: 0, platform: "shared" },
          { title: "原生 EPUB 轻小说解析、目录书签与双端文本偏移量（Offset）对齐", status: 0, platform: "shared", ver: "v2.4.2" },
          { title: "轻小说正文章内插图高清独立浏览与缓存修复", status: 0, platform: "shared", ver: "v2.5.0" },
          { title: "日语竖排（纵书）与 Ruby 振假名注音排版支持", status: 2, platform: "shared" },
          { title: "系统神经语音朗读（TTS 听书模式）与锁屏媒体控制", status: 2, platform: "shared" },
        ],
      },
    ],
  },
  {
    id: "sources-ecosystem",
    title: "图源生态与 Mihon / Tachimanga 兼容层",
    groups: [
      {
        title: "Aidoku (.aix) 图源管理",
        items: [
          { title: "基于 AidokuMacRunner 的双端统一 Wasm (.aix) 图源运行时", status: 0, platform: "shared", ver: "v2.0" },
          { title: "本机 .aix 插件导入、图源置顶、本机独立停用与三级内容分级过滤", status: 0, platform: "shared", ver: "v2.2.8" },
          { title: "跨图源并发全局搜索（置顶图源优先排序）与搜索预设记忆", status: 0, platform: "shared" },
          { title: "主流社区书源专项登录适配（Wenku8、Picacomic、NoyAcg、再漫画等）", status: 0, platform: "shared", ver: "v2.5.0" },
          { title: "自定义图源索引源（Custom Source Index）校验与可移植图源偏好恢复", status: 0, platform: "shared", ver: "v2.7.0" },
        ],
      },
      {
        title: "Mihon 与 Tachimanga 扩展桥接",
        items: [
          { title: "Mihon / Tachiyomi HttpSource 扩展无缝注入原生书架、搜索与阅读器", status: 0, platform: "shared", ver: "v2.5.0" },
          { title: "原生兼容 Keiyoushi / Tachimanga index.pb Protobuf 扩展仓库与本地 .apk 安装", status: 0, platform: "shared", ver: "v2.6.0" },
          { title: "macOS 本机沙盒托管扩展运行时与全类型图源偏好配置实时编辑", status: 0, platform: "mac", ver: "v2.5.0" },
          { title: "已装图源连通性批量测速面板与失效镜像域名一键切换", status: 2, platform: "shared" },
        ],
      },
    ],
  },
  {
    id: "private-servers",
    title: "私人书库与本地馆藏",
    groups: [
      {
        title: "OPDS 1.x 与 Shiori Server",
        items: [
          { title: "标准 OPDS 1.x 书目浏览、免入库直连阅读与整卷批量离线下载", status: 0, platform: "shared", ver: "v2.4.0" },
          { title: "Shiori Server (/api/v1) 作用域 Bearer 认证、游标分页与增量变更核对", status: 0, platform: "shared", ver: "v1.33" },
          { title: "Shiori Server 跨设备逐卷进度比对、双向书签同步与只读权限保护", status: 0, platform: "shared", ver: "v2.4.2" },
          { title: "macOS 批量拖拽 CBZ / 无损图像 EPUB 幂等入库与系列缺卷只读提示", status: 0, platform: "mac", ver: "v2.3.0" },
        ],
      },
      {
        title: "自建媒体库与本机文件",
        items: [
          { title: "Komga 原生书库直连与在线逐话流式阅读", status: 0, platform: "shared", ver: "v1.19" },
          { title: "Kavita 原生书库 Auth Key 免密码直连支持", status: 0, platform: "shared", ver: "v1.20" },
          { title: "Suwayomi-Server v2.4+ 原生书库协议直连", status: 0, platform: "shared", ver: "v1.21" },
          { title: "本机 CBZ / ZIP / EPUB 文件导入独立本地书架与系列归组", status: 0, platform: "shared" },
          { title: "iPhone / iPad 局域网 Wi-Fi 浏览器拖拽无线传书入库", status: 2, platform: "ios" },
          { title: "Calibre Content Server 轻小说系列与标签元数据深度映射", status: 2, platform: "shared" },
        ],
      },
    ],
  },
  {
    id: "ocr-dictionary",
    title: "OCR 识字、查词与生词笔记",
    groups: [
      {
        title: "漫画离线识字与词典联动",
        items: [
          { title: "漫画单页离线 OCR 文字识别（日 / 简 / 繁 / 英自动识别与手动语种切换）", status: 0, platform: "shared", ver: "v1.16" },
          { title: "macOS 悬浮 Liquid Glass 识字检视器与 iOS 底部抽屉式识字面板", status: 0, platform: "shared", ver: "v2.2.7" },
          { title: "系统内置词典查词与本机离线 Yomitan 词典包导入查询", status: 0, platform: "shared", ver: "v1.17" },
          { title: "生词本与阅读笔记（自动绑定作品、章节、页码与原文上下文，支持按书导出）", status: 0, platform: "shared", ver: "v1.17" },
          { title: "复杂竖排艺术字与手写分镜下 OCR 段落排序精度持续优化", status: 3, platform: "shared" },
          { title: "生词本一键导出 Anki 记忆牌组（.apkg / TSV）与掌握度标记", status: 2, platform: "shared" },
          { title: "轻小说阅读器正文划词直连离线 Yomitan 词典浮层", status: 2, platform: "shared" },
        ],
      },
    ],
  },
  {
    id: "sync-backup",
    title: "同步、备份与跨源迁移",
    groups: [
      {
        title: "多端同步与无损备份恢复",
        items: [
          { title: "双端 WebDAV 增量合并同步（无需 CloudKit，支持离线书架缓存核验）", status: 0, platform: "shared" },
          { title: "统一 .aib 二进制备份导出、原子写入字节校验与本机定期自动轮换备份", status: 0, platform: "shared" },
          { title: "Tachimanga (.tmb) 与 Mihon (.tachibk / .proto.gz) 备份分类与进度无损导入", status: 0, platform: "shared", ver: "v2.6.1" },
          { title: ".aib 备份档案只读预览检视器与上游 sourceLists 图源列表选择性恢复", status: 0, platform: "shared", ver: "v2.7.0" },
          { title: "可选 iCloud Drive 归档目录自动备份与导出备份端到端密码加密", status: 2, platform: "shared" },
        ],
      },
      {
        title: "跨源迁移与离线缓存",
        items: [
          { title: "书源迁移中心：单本换源与按源批量自动匹配、封面核对与历史话数精确映射", status: 0, platform: "shared", ver: "v2.4.4" },
          { title: "离线章节批量下载队列、断点续传与按作品空间清理面板", status: 0, platform: "shared" },
        ],
      },
    ],
  },
  {
    id: "tracking-delivery",
    title: "追更、统计、隐私与分发渠道",
    groups: [
      {
        title: "追更提醒与外部追踪",
        items: [
          { title: "启动与定时新章检查（同源串行限流保护、iOS 后台刷新续查与新章角标）", status: 0, platform: "shared" },
          { title: "本机阅读时长统计、近七日趋势、月历与年度阅读回顾热力图", status: 0, platform: "shared", ver: "v2.8.0" },
          { title: "Bangumi 个人访问令牌绑定与单向已读章节进度上报", status: 0, platform: "shared", ver: "v1.14" },
          { title: "AniList GraphQL v2 单向阅读进度追踪绑定", status: 0, platform: "shared", ver: "v2.8.0" },
          { title: "MyAnimeList v2 与 Shikimori OAuth2 PKCE 官方公开客户端单向进度追踪", status: 0, platform: "shared", ver: "v2.9.0" },
        ],
      },
      {
        title: "隐私保护与发布生态",
        items: [
          { title: "无痕阅读模式（当次会话不记历史、不覆盖原进度、不计入时长统计）", status: 0, platform: "shared", ver: "v1.12" },
          { title: "后台多任务隐私模糊遮罩与生物识别（Face ID / Touch ID）解锁保护", status: 0, platform: "ios", ver: "v1.12" },
          { title: "macOS Homebrew Cask (astrolithia/tap)、DMG 构建与独立沙盒离线验收包", status: 0, platform: "mac" },
          { title: "iOS / iPadOS 侧载源自动发布工作流（AltStore / SideStore / Feather / LCSign）", status: 0, platform: "ios", ver: "v2.6.2" },
          { title: "Shiori 官方产品站、在线文档中心与交互式开发路线图", status: 0, platform: "shared", ver: "已上线" },
        ],
      },
    ],
  },
];

export function getRoadmapStats(modules: RoadmapModule[] = ROADMAP_MODULES) {
  const counts: Record<RoadmapStatus, number> = { 0: 0, 1: 0, 2: 0, 3: 0 };
  for (const mod of modules) {
    for (const grp of mod.groups) {
      for (const item of grp.items) {
        counts[item.status] += 1;
      }
    }
  }
  const total = counts[0] + counts[1] + counts[2] + counts[3];
  const pctDone = total > 0 ? Math.round((counts[0] / total) * 100) : 0;
  return {
    done: counts[0],
    doing: counts[1],
    planned: counts[2],
    issue: counts[3],
    total,
    pctDone,
    moduleCount: modules.length,
  };
}
