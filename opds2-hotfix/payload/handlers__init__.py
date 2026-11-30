#!/usr/bin/python
# -*- coding: UTF-8 -*-


def routes():
    from . import book
    from . import user
    from . import meta
    from . import static_files
    from . import opds
    from . import opds2          # [OPDS2] 新增：OPDS 2.0 (application/opds+json) 服务端
    from . import admin
    from . import scan
    from . import assistant
    from . import audio
    from . import mcp
    from . import barcode
    from . import toolbox
    from . import tts
    from . import koreader
    from . import version
    from . import takedown

    routes = []
    routes += assistant.routes()
    routes += mcp.routes()
    routes += admin.routes()
    routes += barcode.routes()
    routes += scan.routes()
    routes += opds.routes()
    routes += opds2.routes()      # [OPDS2] 新增；与 1.2 的 /opds 并存，互不干扰
    routes += book.routes()
    routes += user.routes()
    routes += meta.routes()
    routes += audio.routes()
    routes += toolbox.routes()
    routes += tts.routes()
    routes += koreader.routes()
    routes += version.routes()
    # 「版权下架」管理接口，必须排在 static_files 的 catch-all 之前
    routes += takedown.routes()
    routes += static_files.routes()
    return routes
