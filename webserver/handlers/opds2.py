#!/usr/bin/env python3
# vim:fileencoding=UTF-8:ts=4:sw=4:sta:et:sts=4:ai
# PoxenStudio@2026
"""OPDS 2.0 (application/opds+json) 服务端适配层。

设计原则：完全复用 ``webserver/handlers/opds.py`` (OPDS 1.2 Atom) 的数据查询、
鉴权、门禁与版权下架拦截，只新增一层 JSON 协议输出；每本书的 links 里带上
指向内置 MyReader 的「流式阅读」入口，Readest / foliate / 月读等 OPDS 2.0
客户端打开即可在线逐页阅读，无需整本下载到本地再打开。

对外路由（前缀 /opds2，与 1.2 的 /opds 并存、互不干扰）：
    /opds2                          根 feed：导航 + 最新书 + 搜索模板
    /opds2/nav/<hex>                导航（全部书按标题/最新、按分类浏览）
    /opds2/category/<cat>/<which>   分类条目
    /opds2/categorygroup/<cat>/<w>  分类首字母分组
    /opds2/search/<query>           搜索
    /opds2/search?q=<query>         搜索（查询参数写法，兼容部分客户端）

鉴权与安全：
    - 路由以 /opds 开头，BaseHandler.should_be_logged_in() 会自动回
      401 + WWW-Authenticate: Basic realm="MyBooks"，客户端可直接填账号；
    - ENABLE_OPDS_SERVICE=false 时返回 503，与 1.2 行为一致；
    - 版权下架书、独本书（sole）在目录阶段就剔除，下载直链仍由 BaseHandler 门禁兜底；
    - 所有输出走 JSON，不存在 XML 注入风险；comments 统一转纯文本。
"""

import json
import logging
from urllib.parse import urlsplit

from calibre import guess_type
from calibre.utils.date import as_utc
from lxml import html as lxml_html
from tornado import web

from webserver import loader
from webserver.i18n import _
from webserver.constants import (
    CALIBRE_COLUMN_CATEGORY,
    CALIBRE_COLUMN_EXT_LINK,
    CALIBRE_COLUMN_FOLDER,
    CALIBRE_COLUMN_LOCATION,
)
from webserver.handlers.opds import (
    OpdsHandler,
    Offsets,
    category_display_name,
    custom_fields_to_display,
    default_feed_title,
    first_char,
    hexlify,
    unhexlify,
)
from webserver.services import book_takedown

CONF = loader.get_settings()

# OPDS 2.0 官方媒体类型（foliate-js 的 isOPDSCatalog() 也认这个值）
OPDS2_TYPE = "application/opds+json"
OPDS2_CONTEXT = "https://opds-spec.org/opds.jsonld"

# 获取链接 rel：open-access 是 OPDS 2.0 里「可直接下载」的标准 rel，
# foliate-js / Readest 会据此识别为 publication 并提供在线阅读。
REL_ACQ = "http://opds-spec.org/acquisition/open-access"
REL_IMAGE = "http://opds-spec.org/image"
REL_THUMB = "http://opds-spec.org/image/thumbnail"
REL_GROUPCAT = "http://opds-spec.org/group"

BASE = "/opds2"


def public_prefix():
    """OPDS 链接的公开前缀（跟随 talebook v26.12.04 / TB-560 的 URL 校验思路）。

    只做规范化与安全校验，不改变既有行为：留空时仍是相对路径（客户端用当前访问
    地址），管理员填了反代地址则原样使用。拒绝协议相对 URL、非 http(s) scheme、
    内嵌凭据与控制字符，避免把 OPDS 链接指向站外或注入响应。
    """
    raw = (CONF.get("opds_url_prefix") or "").strip()
    if not raw:
        return ""
    if raw.startswith("//") or any(ch in raw for ch in "\r\n\t "):
        logging.warning("[OPDS2] 忽略不安全的 opds_url_prefix=%r", raw)
        return ""
    parts = urlsplit(raw)
    if parts.scheme and parts.scheme not in ("http", "https"):
        logging.warning("[OPDS2] 忽略非 http(s) 的 opds_url_prefix=%r", raw)
        return ""
    if parts.username or parts.password or parts.query or parts.fragment:
        logging.warning("[OPDS2] 忽略含凭据/查询串的 opds_url_prefix=%r", raw)
        return ""
    return raw.rstrip("/")


def assert_safe_href(href):
    """输出前校验链接：绝对 URL 只能是 http(s) 且不带凭据（参考 39c96ef2）。"""
    parts = urlsplit(href)
    if parts.scheme and (
        parts.scheme not in ("http", "https") or parts.username or parts.password
    ):
        raise ValueError("unsafe OPDS href: %r" % href)
    return href


# ---------------------------------------------------------------------------
# 工具函数
# ---------------------------------------------------------------------------
def iso8601(dt):
    """calibre 的 datetime → OPDS 2.0 要求的 ISO-8601 UTC 字符串。"""
    if dt is None:
        return None
    try:
        return as_utc(dt).strftime("%Y-%m-%dT%H:%M:%SZ")
    except Exception:
        return None


def field(item, fm, key, default=None):
    """安全读取 FIELD_MAP 字段，缺列时返回默认值而不是抛错。"""
    try:
        return item[fm[key]]
    except (KeyError, IndexError, TypeError):
        return default


def plain_text(raw):
    """把 calibre 的 HTML 评论压成纯文本摘要，避免把标签带进 JSON summary。"""
    if not raw:
        return None
    try:
        return lxml_html.fragment_fromstring("<div>%s</div>" % raw).text_content().strip() or None
    except Exception:
        return str(raw).strip() or None


def url_for(name, **kw):
    urls = {
        "opds2": BASE,
        "nav": BASE + "/nav/%(which)s",
        "category": BASE + "/category/%(category)s/%(which)s",
        "categorygroup": BASE + "/categorygroup/%(category)s/%(which)s",
        "search": BASE + "/search/%(query)s",
    }
    return urls[name] % kw


def nav_link(href, title, rel=None, type_=OPDS2_TYPE, **extra):
    link = {"href": assert_safe_href(href), "title": title, "type": type_}
    if rel:
        link["rel"] = rel
    link.update(extra)
    return link


def publication(item, db, updated, prefix):
    """把一条 calibre 书记录转成 OPDS 2.0 Publication 对象。"""
    fm = db.FIELD_MAP
    bid = field(item, fm, "id")
    title = field(item, fm, "title") or _("Unknown")
    authors = field(item, fm, "authors") or ""
    author_list = [{"name": a.replace("|", ",")} for a in authors.split(",") if a]

    meta = {
        "identifier": "urn:uuid:%s" % (field(item, fm, "uuid") or bid),
        "title": title,
        "author": author_list,
        "modified": iso8601(updated),
        "published": iso8601(field(item, fm, "timestamp")),
    }

    tags = field(item, fm, "tags") or ""
    subjects = [{"name": t.strip()} for t in tags.split(",") if t.strip()]
    if subjects:
        meta["subject"] = subjects

    series = field(item, fm, "series")
    if series:
        try:
            position = float(field(item, fm, "series_index", 0) or 0)
        except (TypeError, ValueError):
            position = 0
        meta["series"] = {"name": series, "position": position}

    summary = plain_text(field(item, fm, "comments"))
    if summary:
        meta["summary"] = summary

    links = []
    formats = [f.strip().lower() for f in (field(item, fm, "formats") or "").split(",") if f.strip()]
    for fmt in formats:
        mime = guess_type("a." + fmt)[0]
        if not mime:
            continue
        links.append({
            "rel": REL_ACQ,
            "href": "%s/api/book/%s.%s?from=opds" % (prefix, bid, fmt),
            "type": mime,
            "title": fmt.upper(),
        })

    # 流式阅读入口：客户端点开即在内置 MyReader 里逐页加载；即便客户端不支持
    # preview，也会用上面的 epub 获取链接边下边解析（foliate 的流式阅读模式）。
    stream_fmt = "epub" if "epub" in formats else (formats[0] if formats else "epub")
    links.append({
        "rel": "preview",
        "href": "%s/readerx/open?bookId=%s&format=%s" % (prefix, bid, stream_fmt),
        "type": "text/html",
        "title": _("Stream read"),
    })
    links.append({
        "rel": "http://opds-spec.org/acquisition/read-in-browser",
        "href": "%s/api/book/%s/read" % (prefix, bid),
        "type": "text/html",
        "title": _("Read in browser"),
    })
    links.append({
        "rel": "alternate",
        "href": "%s/api/book/%s" % (prefix, bid),
        "type": "text/html",
        "title": _("Book detail"),
    })

    images = [
        {"href": "%s/get/thumb_240_320/%s.jpg?size=240x320&from=opds" % (prefix, bid),
         "type": "image/jpeg", "rel": REL_IMAGE},
        {"href": "%s/get/thumb_120_200/%s.jpg?size=120x200&from=opds" % (prefix, bid),
         "type": "image/jpeg", "rel": REL_THUMB},
    ]

    return {"metadata": meta, "links": links, "images": images}


# ---------------------------------------------------------------------------
# Handler
# ---------------------------------------------------------------------------
class Opds2Handler(OpdsHandler):
    """继承 OpdsHandler，直接复用 check_opds_enabled / 查询 / 鉴权上下文。"""

    def write_feed(self, feed, updated=None):
        if updated is not None:
            self.set_header("Last-Modified", self.last_modified(updated))
        self.set_header("Content-Type", OPDS2_TYPE + "; charset=UTF-8")
        # 跟随 talebook v26.12.04 / TB-560：目录含私有书，禁止共享/中间缓存。
        self.set_header("Cache-Control", "private, no-cache")
        self.write(json.dumps(feed, ensure_ascii=False))

    def base_feed(self, title, id_, updated, links=None):
        return {
            "@context": OPDS2_CONTEXT,
            "metadata": {
                "title": title,
                "id": id_,
                "modified": iso8601(updated),
            },
            "links": links or [],
        }

    def pagination_links(self, page_url, offsets, up_url):
        links = [
            nav_link(BASE, _("Start"), rel="start"),
            nav_link(up_url or BASE, _("Up"), rel="up"),
            nav_link(page_url, _("Self"), rel="self"),
            nav_link(page_url + "?offset=0", _("First"), rel="first"),
            nav_link(page_url + "?offset=%d" % max(0, (offsets.total - 1) // offsets.page_size * offsets.page_size), _("Last"), rel="last"),
        ]
        if offsets.offset > 0:
            links.append(nav_link(page_url + "?offset=%d" % offsets.previous_offset, _("Previous"), rel="previous"))
        if offsets.next_offset > -1:
            links.append(nav_link(page_url + "?offset=%d" % offsets.next_offset, _("Next"), rel="next"))
        return links

    def apply_pagination(self, feed, page_url, offsets, up_url):
        """标准 OPDS 2.0 分页：links + metadata（跟随 talebook TB-560 / 909d86e4）。"""
        feed["links"] = self.pagination_links(page_url, offsets, up_url)
        feed["metadata"].update(
            {
                "numberOfItems": offsets.total,
                "itemsPerPage": offsets.page_size,
                "currentPage": offsets.offset // offsets.page_size + 1,
            }
        )
        return feed

    def hidden_categories(self):
        hidden = {"formats", "identifiers", CALIBRE_COLUMN_EXT_LINK}
        if not CONF.get("ENABLE_FOLDER_BROWSE", False):
            hidden.add(CALIBRE_COLUMN_FOLDER)
        if not CONF.get("ENABLE_PHYSICAL_BOOKS", True):
            hidden.add(CALIBRE_COLUMN_LOCATION)
        return hidden

    def publication_feed(self, ids, offset, page_url, up_url, id_, sort_by="title", ascending=True, feed_title=None):
        """共用的图书列表 feed（复用 1.2 的查询/过滤/分页逻辑）。"""
        idx = self.calibre_db.FIELD_MAP["id"]
        if not ids:
            raise web.HTTPError(404, reason="No books found")
        sole_ids = self.all_soled_ids()
        ids = [i for i in ids if i not in sole_ids and not book_takedown.is_takedown(i)]
        if not ids:
            raise web.HTTPError(404, reason="No books found")
        items = [x for x in self.calibre_db.data.iterall() if x[idx] in ids]
        self.sort(items, sort_by, ascending)

        max_items = CONF["opds_max_items"]
        offsets = Offsets(offset, max_items, len(items))
        items = items[offsets.offset: offsets.offset + max_items]

        updated = self.calibre_db.last_modified()
        feed = self.base_feed(feed_title or default_feed_title(), id_, updated)
        self.apply_pagination(feed, page_url, offsets, up_url)
        feed["publications"] = [
            publication(x, self.calibre_db, updated, public_prefix()) for x in items
        ]
        return self.write_feed(feed, updated)

    def root_feed(self):
        categories = self.calibre_db.get_categories()
        category_meta = self.calibre_db.field_metadata
        hidden = self.hidden_categories()
        updated = self.calibre_db.last_modified()

        feed = self.base_feed(default_feed_title(), "urn:mybooks:opds2:root", updated)
        feed["links"] = [
            nav_link(BASE, _("Start"), rel="start"),
            nav_link(BASE, _("Self"), rel="self"),
            {
                "rel": "search",
                "href": BASE + "/search/{searchTerms}",
                "type": OPDS2_TYPE,
                "templated": True,
                "title": _("Search"),
            },
            nav_link(public_prefix() + "/library", "MyReader", rel="alternate", type_="text/html"),
        ]

        navigation = [
            nav_link(BASE + "/nav/" + hexlify("Onewest"), _("Newest")),
            nav_link(BASE + "/nav/" + hexlify("Otitle"), _("Title")),
        ]
        for category in sorted(categories, key=lambda c: category_meta.get(c, {}).get("name", c).lower()):
            if not categories[category] or category in hidden:
                continue
            meta = category_meta.get(category, None)
            if meta is None:
                continue
            if category_meta.is_ignorable_field(category) and category not in custom_fields_to_display(self.calibre_db):
                continue
            title = _(category_display_name(category, meta))
            navigation.append(
                nav_link(BASE + "/nav/" + hexlify("N" + category), _("By {0}").format(title))
            )
        feed["navigation"] = navigation

        # 首页直接带一页最新书，Readest 等客户端一进来就有内容可流式阅读
        idx = self.calibre_db.FIELD_MAP["id"]
        sole_ids = self.all_soled_ids()
        ids = [i for i in self.calibre_db_cache.search("")
               if i not in sole_ids and not book_takedown.is_takedown(i)]
        items = [x for x in self.calibre_db.data.iterall() if x[idx] in ids]
        self.sort(items, "timestamp", False)
        items = items[:CONF["opds_max_items"]]
        feed["publications"] = [
            publication(x, self.calibre_db, updated, public_prefix()) for x in items
        ]
        return self.write_feed(feed, updated)

    def nav_feed(self, which, offset=0):
        page_url = url_for("nav", which=which)
        up_url = BASE
        which = unhexlify(which)
        type_, which = which[0], which[1:]
        if type_ == "O":
            sort = "timestamp" if which == "newest" else "title"
            ascending = which == "title"
            title = {"newest": _("Newest"), "title": _("Title")}.get(which, which)
            return self.publication_feed(
                list(self.calibre_db_cache.search("")), offset, page_url, up_url,
                "urn:mybooks:opds2:all:" + sort, sort_by=sort, ascending=ascending,
                feed_title=default_feed_title() + " :: " + _("By {0}").format(title),
            )
        if type_ == "N":
            return self.category_feed(which, page_url, up_url, offset)
        raise web.HTTPError(404, reason="Not found")

    def category_feed(self, category, page_url, up_url, offset=0):
        categories = self.calibre_db.get_categories()
        if category not in categories:
            raise web.HTTPError(404, reason="Category %r not found" % category)
        items = categories[category]
        updated = self.calibre_db.last_modified()
        category_meta = self.calibre_db.field_metadata
        title = _("By {0}").format(_(category_display_name(category, category_meta.get(category, {}))))

        MAX_ITEMS = CONF["opds_max_ungrouped_items"]
        feed = self.base_feed(default_feed_title() + " :: " + title, "urn:mybooks:opds2:cat:" + category, updated)

        if len(items) <= MAX_ITEMS:
            offsets = Offsets(offset, CONF["opds_max_items"], len(items))
            self.apply_pagination(feed, page_url, offsets, up_url)
            page = list(items)[offsets.offset: offsets.offset + CONF["opds_max_items"]]
            feed["navigation"] = [
                nav_link(
                    BASE + "/category/" + hexlify(category) + "/" + hexlify(
                        ("I" + str(item.id) + ":" + item.category) if item.id is not None else ("N" + item.name)
                    ),
                    item.sort if item.use_sort_as_name else item.name,
                )
                for item in page
            ]
        else:
            groups = {}
            for x in items:
                c = first_char(x).upper()
                groups[c] = groups.get(c, 0) + 1
            offsets = Offsets(offset, CONF["opds_max_items"], len(groups))
            self.apply_pagination(feed, page_url, offsets, up_url)
            page = sorted(groups)[offsets.offset: offsets.offset + CONF["opds_max_items"]]
            feed["navigation"] = [
                nav_link(BASE + "/categorygroup/" + hexlify(category) + "/" + hexlify(c), c) for c in page
            ]
        return self.write_feed(feed, updated)

    def categorygroup_feed(self, category, which, offset=0):
        categories = self.calibre_db.get_categories()
        if category not in categories:
            raise web.HTTPError(404, reason="Category not found")
        items = [x for x in categories[category] if first_char(x).lower() == which.lower()]
        if not items:
            raise web.HTTPError(404, reason="No items in group")
        page_url = url_for("categorygroup", category=hexlify(category), which=hexlify(which))
        up_url = url_for("nav", which=hexlify("N" + category))
        updated = self.calibre_db.last_modified()
        offsets = Offsets(offset, CONF["opds_max_items"], len(items))
        page = list(items)[offsets.offset: offsets.offset + CONF["opds_max_items"]]
        feed = self.base_feed(
            default_feed_title() + " :: " + category + " :: " + which,
            "urn:mybooks:opds2:group:" + category + ":" + which, updated,
        )
        self.apply_pagination(feed, page_url, offsets, up_url)
        feed["navigation"] = [
            nav_link(
                BASE + "/category/" + hexlify(category) + "/" + hexlify(
                    ("I" + str(item.id) + ":" + item.category) if item.id is not None else ("N" + item.name)
                ),
                item.sort if item.use_sort_as_name else item.name,
            )
            for item in page
        ]
        return self.write_feed(feed, updated)

    def category_books(self, category, value, offset=0):
        categories = self.calibre_db.get_categories()
        if category not in categories:
            raise web.HTTPError(404, reason="Category not found")
        page_url = url_for(
            "category", category=hexlify(category), which=hexlify("I" + str(value) + ":" + category)
        )
        up_url = url_for("nav", which=hexlify("N" + category))
        q = "tags" if category == "news" else category
        ids = self.calibre_db.get_books_for_category(q, value)
        return self.publication_feed(
            ids, offset, page_url, up_url, "urn:mybooks:opds2:cat:" + category + ":" + str(value),
            sort_by="series" if category == "series" else "title",
        )

    def search_feed(self, query, offset=0):
        page_url = url_for("search", query=query)
        try:
            ids = self.search_for_books(query)
        except Exception:
            raise web.HTTPError(404, reason="Search: %r not understood" % query)
        return self.publication_feed(
            ids, offset, page_url, BASE, "urn:mybooks:opds2:search:" + query,
            feed_title=default_feed_title() + " :: " + _("Search") + ": " + query,
        )


class Opds2Index(Opds2Handler):
    def get(self):
        self.check_opds_enabled()
        return self.root_feed()


class Opds2Nav(Opds2Handler):
    def get(self, which):
        self.check_opds_enabled()
        return self.nav_feed(which, offset=self.get_argument("offset", 0))


class Opds2Category(Opds2Handler):
    def get(self, category, which):
        self.check_opds_enabled()
        category, which = unhexlify(category), unhexlify(which)
        # 分类条目链接形如 /opds2/category/<hex(category)>/<hex("I<id>:<category>")>
        # 与 1.2 的 opds_category 对齐：只接受按 id 的分类项，复合列按 lookup key 处理。
        if which.startswith("I"):
            rest = which[1:]
            p = rest.find(":")
            value = rest[:p] if p >= 0 else rest
            cat = rest[p + 1:] if p >= 0 else category
            if p >= 0 and not cat:
                raise web.HTTPError(404, reason="Category not found")
            try:
                value = int(value[:value.find(":")]) if ":" in value else int(value)
            except ValueError:
                pass  # 复合列：保留字符串 lookup key
            return self.category_books(cat, value, self.get_argument("offset", 0))
        raise web.HTTPError(404, reason="Non id categories not supported")


class Opds2CategoryGroup(Opds2Handler):
    def get(self, category, which):
        self.check_opds_enabled()
        return self.categorygroup_feed(unhexlify(category), unhexlify(which), self.get_argument("offset", 0))


class Opds2Search(Opds2Handler):
    def get(self, which=None):
        self.check_opds_enabled()
        query = which or self.get_argument("q", "") or self.get_argument("query", "")
        if not query:
            raise web.HTTPError(400, reason="Missing search query")
        return self.search_feed(query, offset=self.get_argument("offset", 0))


def routes():
    return [
        (r"/opds2/?", Opds2Index),
        (r"/opds2/search/?", Opds2Search),
        (r"/opds2/search/(.*)", Opds2Search),
        (r"/opds2/nav/(.*)", Opds2Nav),
        (r"/opds2/category/(.*)/(.*)", Opds2Category),
        (r"/opds2/categorygroup/(.*)/(.*)", Opds2CategoryGroup),
    ]
