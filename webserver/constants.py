#!/usr/bin/python
# -*- coding: UTF-8 -*-
CHROME_HEADERS = {
    "Accept-Language": "zh-CN,zh;q=0.8,zh-TW;q=0.6",
    "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,image/webp,*/*;q=0.8",
    "User-Agent": "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36",
}

CHROME_MOBILE_HEADERS = {
    "Accept-Language": "zh-CN,zh;q=0.8,zh-TW;q=0.6",
    "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,image/webp,*/*;q=0.8",
    "User-Agent": "Mozilla/5.0 (Linux; U; Android 16;) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Mobile Safari/537.36",
}

CUSTOM_COVER_IMAGE = "/data/books/logo/default_cover.jpg"

DEFAULT_ISBN = "0000000000001"

CALIBRE_ERROR_FLAG = "<*ERROR*>"
# fb2（FictionBook2）为 calibre 内置元数据读写的 XML 电子书，MyReader 阅读器原生渲染
# 第二行起为 Calibre 原生可转换的额外输入格式：打开时自动转为 EPUB 后由网页流式阅读器阅读，
# 入库/下载照常可用。Calibre 对这些格式的输入支持是内置于 ebook-convert 的，无需额外依赖。
SUPPORTED_EBOOK_FORMATS = [
    "azw3", "epub", "mobi", "pdf", "txt", "azw", "docx", "fb2",
    # 其他可被 Calibre 转成 EPUB 的阅读源格式
    "lit", "pdb", "prc", "rb", "snb", "tcr", "lrf",
    "rtf", "odt", "html", "htm", "azw1", "tpz",
]
# 扫描版/漫画包（DJVU/UVZ/CBZ）：入库前校验容器、以文件名编目为底、同名多候选按新书入库；不可转换。见 base/book_files.py
SCANNED_DOCUMENT_FORMATS = ["djvu", "uvz", "cbz"]
# 允许上传/扫描入库的全部格式
ACCEPTED_BOOK_FORMATS = SUPPORTED_EBOOK_FORMATS + SCANNED_DOCUMENT_FORMATS
# 网页端无原生阅读器、需要自动转 EPUB 后才能流式阅读的源格式。
# 已排除：epub（阅读格式本身）、txt（专用阅读器）、pdf（PDF.js）、
# fb2/cbz（MyReader 内嵌）、djvu（DjVu.js）。docx 旧逻辑是转 PDF，现统一改为转 EPUB。
EPUB_CONVERTIBLE_FORMATS = [
    "mobi", "azw", "azw3", "docx",
    "lit", "pdb", "prc", "rb", "snb", "tcr", "lrf",
    "rtf", "odt", "html", "htm", "azw1", "tpz",
]
META_WRITABLE_FORMATS = ["epub", "azw3", "pdf", "djvu", "cbz", "fb2"]
SUPPORTED_AUDIO_FORMATS = ['.mp3', ".m4a", ".m4b", ".wav", ".wma", ".opus"]
# 有声书字幕文件格式（与音频文件同目录同名，如 0001_第一章.wav -> 0001_第一章.srt）
SUPPORTED_SUBTITLE_FORMATS = ['.srt', '.vtt']

COLUMN_CATEGORY = "category"
CALIBRE_COLUMN_CATEGORY = "#category"

COLUMN_FOLDER = "folder"
CALIBRE_COLUMN_FOLDER = "#folder"

# 书籍来源
COLUMN_BOOK_TYPE = "book_type"
CALIBRE_COLUMN_BOOK_TYPE = "#book_type"
BOOK_TYPE_EBOOK = 0  # 电子书
BOOK_TYPE_PHYSICAL = 1  # 实体书

# 物理书籍数量
COLUMN_PHY_COUNT = "book_count"
CALIBRE_COLUMN_PHY_COUNT = "#book_count"

# 外部链接
COLUMN_EXT_LINK = "ext_link"
CALIBRE_COLUMN_EXT_LINK = "#ext_link"

# 实体书的位置
COLUMN_LOCATION = "location"
CALIBRE_COLUMN_LOCATION = "#location"

# 动态封面
COLUMN_DYNAMIC_COVER = "dynamic_cover"
CALIBRE_COLUMN_DYNAMIC_COVER = "#dynamic_cover"

# MyBooks 位标记（4.9.0 跟随）：书卡 AI 可用标识等
COLUMN_MYBOOKS_FLAG = "mybooks_flag"
CALIBRE_COLUMN_MYBOOKS_FLAG = "#mybooks_flag"

# 译者
COLUMN_TRANSLATORS = "translators"
CALIBRE_COLUMN_TRANSLATORS = "#translators"

# 演播者（有声书朗读者）。ID3 的 artist 字段填的往往是播音员而非作者，
# 见 webserver/services/audios_import.py 的 narrator 提取逻辑。
COLUMN_NARRATOR = "narrator"
CALIBRE_COLUMN_NARRATOR = "#narrator"

# 书籍目录结构（markdown格式，保留层次），见 webserver/services/catalog.py
COLUMN_CATALOG = "catalog"
CALIBRE_COLUMN_CATALOG = "#catalog"

# 作者已锁定：1 = 用户在界面上手动改过作者，后续自动刮削不再覆盖作者字段
# （其他字段如封面、简介、标签仍会正常更新）
# 见 webserver/base/author_norm.py 的 lock_author / is_author_locked
COLUMN_AUTHOR_LOCKED = "author_locked"
CALIBRE_COLUMN_AUTHOR_LOCKED = "#author_locked"

# Audio related constants
ENABLE_VIP_QUOTA_KEY = "ENABLE_VIP_QUOTA"
ENABLE_AUDIO_CONVERSION_LOG = "ENABLE_AUDIO_CONVERSION_LOG"

# 每用户每日下载配额，见 webserver/services/download_quota_service.py
ENABLE_DOWNLOAD_QUOTA_KEY = "ENABLE_DOWNLOAD_QUOTA"
GLOBAL_DOWNLOAD_QUOTA_KEY = "GLOBAL_DOWNLOAD_QUOTA"

# Performance profiling options
# 当设置中此选项设为True时，表示每隔5分钟对后台占用的内存进行统计分析
# 统计的结果输出到/data/logs/profiling.log中
# 同时统计后台各接口调用的次数、平均耗时、最大耗时的数据
ENABLE_PROFILE = "ENABLE_PROFILE"
PROFILE_INTERVAL = "PROFILE_INTERVAL"
PROFILE_OUTPUT_INTERVAL = 5 * 60  # 每5分钟输出一次性能分析结果（单位：秒）
PROFILE_LOG_PATH = "/data/log/profiling.log"  # 性能分析日志文件路径

ENABLE_OPDS_SERVICE = "ENABLE_OPDS_SERVICE"
ENABLE_PODCAST_SERVICE = "ENABLE_PODCAST_SERVICE"

DEEPSEEK_API_BASE = "https://api.deepseek.com"

AUTO_FILL_META = "auto_fill_meta"
META_SELECTED_SOURCES = "META_SELECTED_SOURCES"
META_SOURCE_GOOGLE = "google"
META_SOURCE_AMAZON = "amazon"
META_SOURCE_XHSD = "xinhua"
META_SOURCE_DOUBAN = "douban"
META_SOURCE_DOUBAN_V2 = "douban_v2"
META_SOURCE_BAIDU = "baidu"
META_SOURCE_YOUSHU = "youshu"
META_SOURCE_NEODB = "neodb"
META_SOURCE_UJXSW = "ujxsw"

# User reading range setting
ALLOW_READ_RANGE_SETTING = "ALLOW_READ_RANGE_SETTING"
DEFAULT_READ_RANGE = "DEFAULT_READ_RANGE"

# audio books
AUDIO_BOOK_IMPORTS = "audiobooks"
AUDIO_META_ALBUM = "album"
AUDIO_META_ARTIST = "artist"
IMPORT_TYPE_EBOOK = 0
IMPORT_TYPE_AUDIOBOOK = 2
IMPORT_TYPE_BAIDU_PAN = 3

# 百度网盘导入凭据键（跟随上游 4.9.0；baidu_pan_open.py 依赖）
BAIDU_PAN_CREDENTIAL_KEYS = (
    "BAIDU_PAN_INSTANCE_ID",
    "BAIDU_PAN_REFRESH_TOKEN",
    "BAIDU_PAN_ACCESS_TOKEN",
    "BAIDU_PAN_ACCESS_TOKEN_EXPIRES_AT",
    "BAIDU_PAN_ACCOUNT",
)

TRADITIONAL_CHINESE_CODE = "zha"
DEFAULT_LANGUAGE_CODE = "zho"
JAPANESE_CODE = "jpn"

UPGRABLE_REVISION = "UPGRABLE_REVISION"
