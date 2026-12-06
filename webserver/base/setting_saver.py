import logging
import os
import time
import traceback
import threading


from webserver import loader, perf
from webserver.i18n import _
from webserver.version import VERSION

CONF = loader.get_settings()

EMAIL_IMPORT_SETTING_KEYS = (
    "ENABLE_EMAIL_IMPORT",
    "EMAIL_IMPORT_IMAP_SERVER",
    "EMAIL_IMPORT_IMAP_PORT",
    "EMAIL_IMPORT_IMAP_SECURITY",
    "EMAIL_IMPORT_POLL_INTERVAL",
    "EMAIL_IMPORT_EXT_WHITELIST",
    "EMAIL_IMPORT_MAX_SIZE_MB",
    "EMAIL_IMPORT_MAX_PER_MESSAGE",
    "EMAIL_IMPORT_MAX_QUARANTINE_MB",
    "EMAIL_IMPORT_RETENTION_DAYS",
    "EMAIL_IMPORT_AFTER_PROCESS",
    "EMAIL_IMPORT_MOVE_FOLDER",
)

# Keys that AdminSettings (app/src/pages/admin/settings.vue) persists to auto.py.
# Kept in sync with the `KEYS` whitelist in webserver.handlers.admin.AdminSettings.post —
# anything outside this set (e.g. computed path settings) must never be written to auto.py.
ADMIN_SETTING_KEYS = (
    "ALLOW_GUEST_DOWNLOAD",
    "ALLOW_GUEST_PUSH",
    "AUTO_CHECKING_NEW_VERSION",
    "ENABLE_DOWNLOAD_QUOTA",
    "ENABLE_USER_MEMOS",
    "GLOBAL_DOWNLOAD_QUOTA",
    "ALLOW_GUEST_READ",
    "ALLOW_GUEST_UPLOAD",
    "ENABLE_SHARE_LINK",
    "REQUIRE_LOGIN",
    "LOGIN_MAX_ATTEMPTS",
    "LOGIN_LOCK_SECONDS",
    "ALLOW_REGISTER",
    "BOOK_NAMES_FORMAT",
    "BOOK_NAV",
    "EPUB_VIEWER",
    "FRIENDS",
    "FOOTER",
    "FOOTER_WATERMARK",
    "HIDE_PROJECT_LINKS",
    "SIDEBAR_ITEMS",
    "SIDEBAR_ITEMS_MIGRATED",
    "HEADER",
    "INVITE_CODE",
    "INVITE_MESSAGE",
    "INVITE_MODE",
    "MAX_UPLOAD_SIZE",
    "CHUNK_UPLOAD_SIZE",
    "RESET_MAIL_CONTENT",
    "RESET_MAIL_TITLE",
    "SIGNUP_MAIL_CONTENT",
    "SIGNUP_MAIL_TITLE",
    "SOCIALS",
    "autoreload",
    "cookie_secret",
    "scan_upload_path",
    "convert_timeout",
    "douban_max_count",           # 豆瓣V2 沿用（每源返回条数）
    "douban_v2_max_per_hour",
    "ujxsw_max_count",
    "auto_fill_meta",
    "auto_fill_qpm",
    "auto_fill_pause_on_throttle",
    "push_title",
    "push_content",
    "site_title",
    "SITE_URL",
    "smtp_password",
    "smtp_server",
    "smtp_port",
    "smtp_username",
    "smtp_encryption",
    "static_host",
    "xsrf_cookies",
    "settings_path",
    "avatar_service",
    "google_analytics_id",
    "site_language",
    "site_timezone",
    "site_icon",
    # 功能模块开关（webserver/base/modules.py 的 MODULES 表）。
    # 六个键必须在这里登记：保存设置时 `dumpfile()` 是**整份覆盖**写回
    # auto.py 的，没登记的键等于不存在 —— 管理员一旦保存设置，模块开关就
    # 被静默抹回默认值。modules.py 里那条注释说的就是这个。
    "ENABLE_MODULE_MULTIUSER",
    "SCAN_IGNORE_DIRS",
    "ENABLE_MODULE_COMMUNITY",
    "ENABLE_MODULE_SHARED_READING",
    "ENABLE_MODULE_AUDIO",
    "ENABLE_MODULE_PHYSICAL",
    "ENABLE_MODULE_AI",
    "ENABLE_BOOKBARN",
    "ENABLE_PHYSICAL_BOOKS",
    "ENABLE_FOLDER_BROWSE",
    "ENABLE_FRIEND_LINKS",
    "ENABLE_BOOKS_TYPE_CONVERT_DIRECT",
    "BOOKBARN_COLLECTION_HOUR",
    "BOOKBARN_TOKEN",
    "ENABLE_RECEIVING_BOOKS",
    "USE_BOOKBARN_PROXY",
    "BOOK2AUDIO_PROXY",
    "LAST_REVISION",
    "DEVICES",
    "AI_ENABLED",
    "AI_MODEL",
    "AI_FILL_PROMPT",
    "AI_MCP_TOKEN",
    "AI_DEEPSEEK_API_KEY",
    "AI_API_URL",
    "AI_ALLOW_SET_CATEGORY",
    "TRANSCRIBE_MODEL",
    "ENABLE_MYNEXUS",
    "MYNEXUS_URL",
    "MYNEXUS_TOKEN",
    "MAIN_PAGE_RANDOM_COUNT",
    "MAIN_PAGE_RECENT_COUNT",
    "RECOMMEND_ENABLE",
    "RECOMMEND_USE_CROWD",
    "INDEX_PAGE_TYPE",
    "DEFAULT_PAGE_SIZE",
    "ENABLE_WEBDAV_SERVICE",
    "WEBDAV_SYNC_FOLDER",
    "ENABLE_AUDIO_CONVERSION_LOG",
    "ENABLE_OPDS_SERVICE",
    "ENABLE_OPDS_AUTH",
    "ENABLE_PODCAST_SERVICE",
    "META_SELECTED_SOURCES",
    "PDF_TILE_WITH_FILE_NAME",
    "ALLOW_NEW_USER_MANAGE_BOOK",
    "ALLOW_NEW_USER_PUSH_BOOK",
    "ALLOW_READ_RANGE_SETTING",
    "DEFAULT_READ_RANGE",
    "ENABLE_AUTO_NEW_USER_APPROVAL",
    "IMPORT_BY_INOTIFY",
    # 这两个曾漏登记：设置页有勾选框，但 AdminSettings.post 用
    # KEYS=list(ADMIN_SETTING_KEYS) 过滤提交，漏登记的键被静默丢弃，
    # 表现为「勾了不响应」。见 tests/test_settings_checkbox_whitelist.py。
    "AUDIO_LINK_TO_EXISTING_BOOK",
    "ENABLE_KOREADER_SERVICE",
    # 有声书导入目录自动轮询：暂无 UI 开关，值可手工写进 auto.py。
    # 必须登记，否则保存设置时 dumpfile() 整份覆盖会把手改的值抹掉。
    "AUDIO_AUTO_IMPORT_ENABLED",
    "AUDIO_AUTO_IMPORT_INTERVAL",
    "IMPORT_CATEGORY_WITH_FOLDER",
    "REMOVE_IMPORTED_FILE",
    "KEEP_UPLOAD_SOURCE_FILE",
    "ENABLE_SERVER_FILE_IMPORT",
    "UPDATE_CATEGORY_WITH_FOLDER_RENAME",
    "LOG_LEVEL_DEBUG",
    "ENABLE_STAMP_FEATURE",
    "STAMP_POSITION",
    "ENABLE_TXT_TO_TXTZ_PLUGIN",
    "SEND_MAIL_FOR_NEW_BOOKS",
    "USE_DYNAMIC_COVER",
    "BATCH_ADD_IN_FORCE",
    "DEFAULT_LANGUAGE",
    "ENABLE_DATA_SYNC",
    "ENABLE_AUTHOR_INFO",
    "ALLOW_USER_DISABLE_STATISTIC",
    "ENABLE_HOMEPAGE_READING_STATS",
    "ENABLE_HOMEPAGE_READING_BOOKS",
    "ENABLE_HOMEPAGE_BOOKLISTS",
    "ENABLE_BOOKLIST_COVER_SCROLL",
    "HOMEPAGE_CONFIG",
    "ENABLE_BOOK_REVIEW",
    "REVIEW_REQUIRES_APPROVAL",
    "ENABLE_BOOK_RECOMMEND_TO_OTHERS",
    "ENABLE_SHARED_NOTES",
    "ENABLE_AUDIO_SUBTITLE",
    "UPLOAD_IGNORE_TITLE_CHECKING",
    "ENABLE_TOOLBOX_DEV_MODE",
    "ENABLE_TOOLBOX_STORE",
    "READER_DICT_MYBOOKS_ENABLED",
    "READER_DICT_BAIKE_ENABLED",
    "READER_MYDICTS",
    # MYNEXUS_TOKEN / MYNEXUS_URL 在上面 AI/MyNexus 分组里已经列过，
    # 这里不要再写一遍：ADMIN_SETTING_KEYS 是 list，重复项会让
    # 「管理页可见键数」比实际多，且保存时同一个键被处理两次。
    # 见 tests/test_setting_saver.py::test_no_duplicate_admin_keys。
    *perf.setting_keys(),
)

def rotate_invite_grant_version(args, conf=None):
    """跟随 talebook v26.12.04 / TB-527（4183c490）：邀请凭证版本轮换。

    管理员重新开启邀请模式，或在启用期间更换访问码时，生成一个新版本并写进
    args；BaseHandler 签发/校验 invited cookie 时带上它，此前签发的凭证随之失效。
    "从未轮换"用空字符串表示，兼容升级前签发的纯时间戳 cookie。
    """
    import uuid

    conf = CONF if conf is None else conf
    invite_enabled = args.get("INVITE_MODE", conf.get("INVITE_MODE")) is True
    invite_code = args.get("INVITE_CODE", conf.get("INVITE_CODE"))
    if invite_enabled and (
        conf.get("INVITE_MODE") is not True or invite_code != conf.get("INVITE_CODE")
    ):
        args["INVITE_GRANT_VERSION"] = uuid.uuid4().hex
    return args


PERSISTABLE_KEYS = frozenset(ADMIN_SETTING_KEYS) | frozenset({
    "ALLOW_GUEST_DOWNLOAD", "ALLOW_GUEST_PUSH", "ALLOW_GUEST_READ", "ALLOW_GUEST_UPLOAD",
    "ALLOW_REGISTER", "BOOK_NAMES_FORMAT", "BOOK_NAV", "EPUB_VIEWER", "FRIENDS", "FOOTER",
    "FOOTER_WATERMARK", "HIDE_PROJECT_LINKS", "SIDEBAR_ITEMS", "HEADER", "INVITE_CODE", "INVITE_MESSAGE",
    "INVITE_MODE", "INVITE_GRANT_VERSION", "MAX_UPLOAD_SIZE", "CHUNK_UPLOAD_SIZE", "RESET_MAIL_CONTENT", "RESET_MAIL_TITLE",
    "SIGNUP_MAIL_CONTENT", "SIGNUP_MAIL_TITLE", "SOCIALS", "autoreload", "cookie_secret",
    "scan_upload_path", "convert_timeout",
    "auto_fill_meta", "push_title", "push_content", "site_title", "smtp_password", "smtp_server",
    "smtp_port", "smtp_username", "smtp_encryption", "static_host", "xsrf_cookies", "settings_path",
    "avatar_service", "google_analytics_id", "site_language", "site_timezone", "site_theme", "site_icon",
    "ENABLE_BOOKBARN", "ENABLE_PHYSICAL_BOOKS", "BOOKBARN_COLLECTION_HOUR", "BOOKBARN_TOKEN",
    # 模块开关也要进持久化白名单：ADMIN_SETTING_KEYS 管「设置页可见」，
    # PERSISTABLE_KEYS 管「dumpfile 时写回 auto.py」。只进前者的话，保存
    # 其他设置时这六个键不会被带上，模块开关会在磁盘上被抹掉。
    "ENABLE_MODULE_MULTIUSER",
    "SCAN_IGNORE_DIRS",
    "ENABLE_MODULE_COMMUNITY",
    "ENABLE_MODULE_SHARED_READING",
    "ENABLE_MODULE_AUDIO",
    "ENABLE_MODULE_PHYSICAL",
    "ENABLE_MODULE_AI",
    "ENABLE_RECEIVING_BOOKS", "USE_BOOKBARN_PROXY", "BOOK2AUDIO_PROXY", "LAST_REVISION", "DEVICES",
    "AI_ENABLED", "AI_MODEL", "AI_MCP_TOKEN", "AI_DEEPSEEK_API_KEY", "AI_API_URL",
    "AI_ALLOW_SET_CATEGORY", "TRANSCRIBE_MODEL",
    "MAIN_PAGE_RANDOM_COUNT", "MAIN_PAGE_RECENT_COUNT", "INDEX_PAGE_TYPE", "DEFAULT_PAGE_SIZE",
    "RECOMMEND_ENABLE", "RECOMMEND_USE_CROWD",
    "ENABLE_WEBDAV_SERVICE", "WEBDAV_SYNC_FOLDER", "ENABLE_KOREADER_SERVICE", "ENABLE_AUDIO_CONVERSION_LOG",
    "ENABLE_OPDS_SERVICE", "ENABLE_OPDS_AUTH", "ENABLE_PODCAST_SERVICE", "META_SELECTED_SOURCES",
    "PDF_TILE_WITH_FILE_NAME", "ALLOW_NEW_USER_MANAGE_BOOK", "ALLOW_NEW_USER_PUSH_BOOK",
    "ALLOW_READ_RANGE_SETTING", "DEFAULT_READ_RANGE", "ENABLE_AUTO_NEW_USER_APPROVAL", "IMPORT_BY_INOTIFY",
    "IMPORT_CATEGORY_WITH_FOLDER", "REMOVE_IMPORTED_FILE", "UPDATE_CATEGORY_WITH_FOLDER_RENAME",
    "LOG_LEVEL_DEBUG", "ENABLE_STAMP_FEATURE", "STAMP_POSITION", "ENABLE_TXT_TO_TXTZ_PLUGIN",
    "SEND_MAIL_FOR_NEW_BOOKS", "USE_DYNAMIC_COVER", "BATCH_ADD_IN_FORCE", "DEFAULT_LANGUAGE",
    "ENABLE_DATA_SYNC", "ENABLE_AUTHOR_INFO", "ALLOW_USER_DISABLE_STATISTIC",
    "ENABLE_HOMEPAGE_READING_STATS", "ENABLE_HOMEPAGE_READING_BOOKS",
    "ENABLE_BOOK_REVIEW", "REVIEW_REQUIRES_APPROVAL", "ENABLE_BOOK_RECOMMEND_TO_OTHERS", "ENABLE_SHARED_NOTES",
    # 手工部署可写进 auto.py 的扫描调参：必须在这里，否则设置页保存时 save_partial
    # 只回写白名单键、dumpfile() 整份覆盖 auto.py，会把手改的值静默抹回默认 4。
    "scan_hash_workers",
})


class SettingsSaver:
    # Settings that are read once at process startup and therefore require a
    # server restart before changes take effect.  Everything else in KEYS is
    # read dynamically from CONF on every request, so no restart is needed.
    RESTART_REQUIRED_KEYS = frozenset({
        "cookie_secret",              # Tornado cookie signing – set at app startup
        "xsrf_cookies",               # Tornado XSRF protection – set at app startup
        "static_host",                # Passed to web.Application via app_settings at startup
        "MAX_UPLOAD_SIZE",            # HTTPServer max_buffer_size computed at startup
        "BOOK_NAMES_FORMAT",          # Calibre path-naming hook applied at startup
        "ENABLE_TXT_TO_TXTZ_PLUGIN",  # Calibre plugin enabled/disabled at startup
        "LOG_LEVEL_DEBUG",            # Logging level configured in setup_logging() at startup
        "douban_v2_max_per_hour",     # DoubanV2 RequestCounter built at plugin import time
    })

    def _check_restart_needed(self, args):
        """Return True if any setting that requires a restart has actually changed."""
        for key in self.RESTART_REQUIRED_KEYS:
            if key in args and args.get(key) != CONF.get(key):
                logging.info("Restart required due to changed setting: %s", key)
                return True
        return False

    def _apply_dynamic_settings(self, args):
        """Apply side effects for settings that take effect at runtime without restart."""
        # IMPORT_BY_INOTIFY: start or stop the file-system monitor service on the fly.
        if "IMPORT_BY_INOTIFY" in args:
            from webserver.services.monitor_service import MonitorService
            enabled = bool(CONF.get("IMPORT_BY_INOTIFY", False))
            if enabled:
                MonitorService().start()
            else:
                MonitorService().stop()

            # 有声书导入目录不在 inotify 监控范围（monitor_service 明确跳过
            # AUDIO_BOOK_IMPORTS），跟随同一个开关启停轮询，避免改完设置还要重启。
            try:
                from webserver.services.audio_auto_import import get_audio_auto_import_service
                svc = get_audio_auto_import_service()
                if enabled and CONF.get("AUDIO_AUTO_IMPORT_ENABLED", True):
                    svc.start()
                else:
                    svc.stop()
            except Exception:
                logging.error("audio_auto_import toggle failed", exc_info=True)

        # ENABLE_WEBDAV_SERVICE or WEBDAV_SYNC_FOLDER changed: discard the cached
        # WSGI app so it is recreated with up-to-date settings on the next request.
        if "ENABLE_WEBDAV_SERVICE" in args or "WEBDAV_SYNC_FOLDER" in args:
            try:
                from webserver.webdav.handler import WebDAVHandler
                WebDAVHandler.reset_app()
            except Exception:
                logging.error(traceback.format_exc())

    def restart_async(self):
        def _delayed_restart():
            try:
                # 留一点时间给当前请求把响应写回客户端
                time.sleep(0.3)
                logging.info("Triggering async restart by exiting current process")
            except Exception:
                logging.error(traceback.format_exc())
            finally:
                # 退出当前进程，由 supervisor/docker 的 autorestart 拉起新进程
                os._exit(0)

        threading.Thread(
            target=_delayed_restart, name="mybooks-restart", daemon=True
        ).start()

    def update_nuxtjs_env(self):
        # update nuxtjs .env file
        nuxtjs_env = (
            """
TITLE="%(site_title)s"
TITLE_TEMPLATE="%%s | %(site_title)s"
"""
            % CONF
        )

        if len(CONF.get("google_analytics_id", "").strip()) > 0:
            logging.debug("google_analytics_id is %s" % CONF.get("google_analytics_id", ""))
            nuxtjs_env += "GOOGLE_ANALYTICS_ID=%s\n" % CONF["google_analytics_id"]

        with open(CONF["nuxt_env_path"], "w", encoding="utf-8") as f:
            f.write(nuxtjs_env)

    def save_partial(self, overrides: dict) -> dict:
        """Persist a small set of settings changes without wiping unrelated
        settings previously saved to auto.py.

        Seeds the args with every currently-active persistable setting from
        CONF, then applies ``overrides`` on top, so keys untouched by the
        caller keep their existing value in auto.py instead of disappearing.
        """
        args = loader.SettingsLoader()
        args.clear()
        for key, val in CONF.items():
            if key in PERSISTABLE_KEYS or key.startswith("SOCIAL_AUTH"):
                args[key] = val
        args.update(overrides)
        return self.save_extra_settings(args)

    def save_extra_settings(self, args, carry_over=True):
        # dumpfile() 是**整份覆盖**：args 里没有的键，auto.py 里就不再有。
        #
        # 设置页的 POST（handlers/admin.py:AdminSettings）自己 new 一个 loader、clear()
        # 之后只填入前端提交的键（还要再过一遍 ADMIN_SETTING_KEYS），所以「只在
        # PERSISTABLE_KEYS、不在 ADMIN_SETTING_KEYS」的键每次保存都会从 auto.py 消失。
        # 历史教训：曾有个分组配置（READER_GROUPS）只由自己的 _persist 走
        # save_partial 写得好好的，管理员之后随便保存一下别的设置，它就被整份覆盖抹掉，
        # 表现为「分组又没有了」。这个总入口就是为防止这类丢失而加的。
        #
        # 统一在这个总入口补一次：CONF 里有、args 里没有的持久化键原样带回。
        # 放在 save_extra_settings 而不是 POST 里，是为了覆盖所有调用方（save_partial、
        # 设置页、以及以后新加的谁）。
        # carry_over=False 留给「首次安装」——那时本来就要按默认值重建整份配置。
        if carry_over:
            for key, val in CONF.items():
                if key not in args and (
                    key in PERSISTABLE_KEYS or key.startswith("SOCIAL_AUTH")
                ):
                    args[key] = val

        # 模块开关的连带效果要在「写入之前、拿得到旧值之时」算好：关掉某个模块
        # 必须把它的主开关一起写进 args（ORDER: 先算出效果，再做 CONF.update，
        # 否则 old_settings 和新值就一样了，判断不出「旧开→新关」）。
        #
        # 只写 MODULE_OFF_SWITCHES / MODULE_ON_SWITCHES 里登记的主开关，
        # 不动数据、密钥和子选项 —— 关掉「有声书」不会删掉音频文件。
        try:
            from webserver.base import modules as feature_modules

            feature_modules.apply_module_switch_effects(args, old_settings=CONF)
        except Exception:  # noqa: BLE001 - 开关联动失败不该让整次保存失败
            logging.error("apply_module_switch_effects failed", exc_info=True)

        # Must check before CONF.update() so we can compare old vs. new values.
        restart_needed = self._check_restart_needed(args)

        if args != CONF:
            CONF.update(args)

        try:
            self.update_nuxtjs_env()
        except Exception:
            logging.error(traceback.format_exc())
            return {
                "err": "file.permission",
                "msg": _("更新配置文件失败！请确保文件的权限为可写入！"),
            }

        args["installed"] = True
        args["installed_version"] = VERSION
        try:
            args.dumpfile()
        except Exception:
            logging.error(traceback.format_exc())
            return {
                "err": "file.permission",
                "msg": _("更新磁盘配置文件失败！请确保配置文件的权限为可写入！"),
            }

        CONF["installed"] = True
        self._apply_dynamic_settings(args)
        if CONF.get("autoreload", False):
            if restart_needed:
                # 异步执行重启命令，避免阻塞当前请求
                self.restart_async()
                return {"err": "ok", "msg": _("保存成功！可能需要5~10秒钟生效！")}
            else:
                return {"err": "ok", "rsp": CONF, "msg": _("设置已保存！")}
        else:
            return {"err": "ok", "rsp": CONF, "msg": _("设置已保存，请重启服务生效！")}
