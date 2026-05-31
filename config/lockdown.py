"""Server extension that blocks downloads of large files (>10MB) while
allowing small-file downloads (CSV submissions, etc.).

Loaded via jupyter_server_config.py.
"""

import os

from jupyter_server.services.contents.largefilemanager import LargeFileManager
from jupyter_server.utils import url_path_join
from jupyter_server.base.handlers import JupyterHandler
from tornado.web import HTTPError

MAX_DOWNLOAD_SIZE = 10 * 1024 * 1024  # 10 MB


def _get_size(path: str) -> int:
    """Return file size in bytes, or 0 if the path doesn't exist."""
    try:
        return os.path.getsize(path)
    except OSError:
        return 0


class LockedContentsManager(LargeFileManager):
    """Refuse content reads for files exceeding MAX_DOWNLOAD_SIZE."""

    def get(self, path, content=True, type=None, format=None):
        if content:
            full_path = os.path.join(self.root_dir, path)
            size = _get_size(full_path)
            if size > MAX_DOWNLOAD_SIZE:
                raise HTTPError(
                    403,
                    f"File exceeds maximum download size "
                    f"({size} > {MAX_DOWNLOAD_SIZE} bytes, ~{MAX_DOWNLOAD_SIZE // (1024*1024)}MB limit)",
                )
        return super().get(path=path, content=content, type=type, format=format)


class LargeFileBlockHandler(JupyterHandler):
    """Block direct file downloads that exceed MAX_DOWNLOAD_SIZE."""

    async def get(self, path):
        root_dir = os.path.abspath(self.settings["contents_manager"].root_dir)
        full_path = os.path.abspath(os.path.join(root_dir, path))
        if os.path.commonpath([root_dir, full_path]) != root_dir:
            raise HTTPError(403, "Access denied")
        size = _get_size(full_path)
        if size == 0:
            raise HTTPError(404, f"File not found: {path}")
        if size > MAX_DOWNLOAD_SIZE:
            self.set_status(403)
            self.finish(
                f"File exceeds maximum download size "
                f"({size} > {MAX_DOWNLOAD_SIZE} bytes, ~{MAX_DOWNLOAD_SIZE // (1024*1024)}MB limit)"
            )
            return
        # Serve small files directly
        import mimetypes
        content_type, _ = mimetypes.guess_type(full_path)
        self.set_header("Content-Type", content_type or "application/octet-stream")
        self.set_header("Content-Length", str(size))
        with open(full_path, "rb") as f:
            self.write(f.read())


class NbconvertBlockHandler(JupyterHandler):
    """Always block nbconvert — notebook export path is not needed."""

    async def get(self, path):
        self.set_status(403)
        self.finish("Notebook export is disabled")


def _jupyter_server_extension_points():
    return [{"module": "lockdown"}]


def _load_jupyter_server_extension(server_app):
    web_app = server_app.web_app
    base_url = web_app.settings["base_url"]
    web_app.add_handlers(
        r".*$",
        [
            (url_path_join(base_url, r"/files/(.*)"), LargeFileBlockHandler),
            (url_path_join(base_url, r"/nbconvert/(.*)"), NbconvertBlockHandler),
        ],
    )
    server_app.log.info("lockdown: size-gated /files (max %dMB), /nbconvert fully blocked", MAX_DOWNLOAD_SIZE // (1024*1024))
