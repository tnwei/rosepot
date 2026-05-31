"""Server extension that blocks all downloads except allowlisted file types.

Each allowed type registers a validator function in _FILE_VALIDATORS.
A validator receives the absolute path and must raise HTTPError on failure.

KEY ARCHITECTURAL NOTE:
  We do NOT register /files/ via web_app.add_handlers().  Tornado matches
  routes in registration order, and jupyter-server already registers its
  built-in AuthenticatedFileHandler on /files/ first.  A new add_handlers()
  call creates a separate host block that Tornado never reaches.

  Instead we replace contents_manager.files_handler_class with
  LockdownFileHandler (which subclasses AuthenticatedFileHandler).  This
  swaps the handler *inside* the default host block so it actually fires.

Loaded via jupyter_server_config.py.
"""

import json
import os
import struct

from jupyter_server.base.handlers import AuthenticatedFileHandler, JupyterHandler
from jupyter_server.utils import url_path_join
from tornado.web import HTTPError

MAX_DOWNLOAD_SIZE = 10 * 1024 * 1024  # 10 MB
_VALIDATE_CHUNK = 4096  # read at most 4 KB for content-based validation

# Maps lowercase extension (with dot, e.g. ".csv") to a validator callable.
# A validator receives the absolute path and raises HTTPError(403, reason)
# if the file is not genuine.  It returns None on success.
_FILE_VALIDATORS: dict[str, callable] = {}


def _get_size(path: str) -> int:
    """Return file size in bytes, or 0 if the path doesn't exist."""
    try:
        return os.path.getsize(path)
    except OSError:
        return 0

def _register(ext: str):
    """Decorator to register a validator for a file extension."""
    def decorate(fn):
        _FILE_VALIDATORS[ext.lower()] = fn
        return fn
    return decorate


def _reject(ext: str, msg: str) -> HTTPError:
    """Convenience: 403 for a failed content validation."""
    return HTTPError(403, f"Not a valid {ext} file: {msg}")


@_register(".csv")
def _validate_csv(full_path: str) -> None:
    """Genuine CSV validator.

    Reads the first _VALIDATE_CHUNK bytes and checks:
      1. Not empty.
      2. First non-whitespace byte is not '{' or '[' (rejects renamed
         .ipynb / JSON).
      3. Contains a newline (no single-line blobs).
      4. Header row contains at least one comma.
    """
    try:
        with open(full_path, "rb") as f:
            chunk = f.read(_VALIDATE_CHUNK)
    except OSError:
        raise _reject(".csv", "cannot read file")

    if not chunk:
        raise _reject(".csv", "empty file")

    stripped = chunk.lstrip()
    if stripped and stripped[0:1] in (b"{", b"["):
        raise _reject(".csv", "content appears to be JSON")

    nl = chunk.find(b"\n")
    if nl == -1:
        raise _reject(".csv", "no newline found in first 4 KB")

    if b"," not in chunk[:nl]:
        raise _reject(".csv", "header row contains no commas")


@_register(".safetensors")
def _validate_safetensors(full_path: str) -> None:
    """Genuine safetensors validator.

    A safetensors file is:  8-byte header (u64 LE = JSON header length),
    followed by the JSON metadata header, then raw tensor data.
    """
    size = os.path.getsize(full_path)
    if size < 8:
        raise _reject(".safetensors", "file too small (min 8 bytes)")

    try:
        with open(full_path, "rb") as f:
            raw_header_size = f.read(8)
    except OSError:
        raise _reject(".safetensors", "cannot read file")

    header_size = struct.unpack("<Q", raw_header_size)[0]

    # sanity: header must be at least 2 bytes ("{}" == empty JSON object)
    # and at most 1 MB (real headers are typically a few KB).
    if header_size < 2:
        raise _reject(".safetensors", f"header size too small ({header_size})")
    max_header = min(size - 8, 1_048_576)
    if header_size > max_header:
        raise _reject(".safetensors", f"header size {header_size} exceeds max {max_header}")

    try:
        with open(full_path, "rb") as f:
            f.seek(8)
            header_json = f.read(header_size)
    except OSError:
        raise _reject(".safetensors", "cannot read JSON header")

    if len(header_json) != header_size:
        raise _reject(".safetensors", "truncated JSON header")

    try:
        json.loads(header_json)
    except (json.JSONDecodeError, UnicodeDecodeError):
        raise _reject(".safetensors", "JSON header is not valid JSON")





def _validate_allowed_file(full_path: str) -> None:
    """Look up the file's extension in the validator registry and run it.

    Raises HTTPError(403) for unknown extensions or validation failures.
    """
    ext = os.path.splitext(full_path)[1].lower()
    validator = _FILE_VALIDATORS.get(ext)
    if validator is None:
        raise HTTPError(403, f"File type '{ext}' is not allowed for download")
    validator(full_path)


class LockdownFileHandler(AuthenticatedFileHandler):
    """Drop-in replacement for the built-in /files/ handler.

    Validates extension, size, and content; then delegates to
    StaticFileHandler for serving.  Registered via
    contents_manager.files_handler_class so it sits inside the default
    Tornado host block and actually fires (unlike add_handlers).
    """

    async def get(self, path: str, include_body: bool = True) -> None:
        # DEBUG: uncomment to verify handler is firing via docker logs
        # self.log.error("[lockdown] FIRED path=%r", path)
        # self.root is set by StaticFileHandler from the 'path' kwarg
        full_path = os.path.join(self.root, path.lstrip("/"))

        # --- size gate ---
        size = _get_size(full_path)
        if size == 0:
            raise HTTPError(404, f"File not found: {path}")
        if size > MAX_DOWNLOAD_SIZE:
            raise HTTPError(
                403,
                f"File exceeds maximum download size "
                f"({size} > {MAX_DOWNLOAD_SIZE} bytes, "
                f"~{MAX_DOWNLOAD_SIZE // (1024 * 1024)}MB limit)",
            )

        # --- allowed-type gate ---
        _validate_allowed_file(full_path)

        # Hand off to StaticFileHandler for actual serving
        await super().get(path, include_body=include_body)


class NbconvertBlockHandler(JupyterHandler):
    """Always block nbconvert — notebook export path is not needed."""

    async def get(self, path):
        self.set_status(403)
        self.finish("Notebook export is disabled")


def _jupyter_server_extension_points():
    return [{"module": "lockdown"}]


def _load_jupyter_server_extension(server_app):
    cm = server_app.contents_manager

    # Swap the /files/ handler BEFORE get_extra_handlers() registers routes
    cm.files_handler_class = LockdownFileHandler

    # FALLBACK: if files_handler_class doesn't hook in, comment out the
    # line above and uncomment below.  This monkey-patches Tornado's
    # default host block directly.
    #
    # from tornado.web import URLSpec
    # for host, handlers in web_app.handlers:
    #     for i, spec in enumerate(handlers):
    #         if isinstance(spec, URLSpec) and "/files/" in spec.regex.pattern:
    #             handlers[i] = URLSpec(
    #                 spec.regex.pattern,
    #                 LockdownFileHandler,
    #                 kwargs=spec.kwargs,
    #                 name=spec.name,
    #             )
    #             server_app.log.warning("[lockdown] monkey-patched /files/")
    #             break

    # Block /nbconvert/ via add_handlers (no files_handler_class hook exists)
    web_app = server_app.web_app
    base_url = web_app.settings["base_url"]
    web_app.add_handlers(
        r".*$",
        [
            (url_path_join(base_url, r"/nbconvert/(.*)"), NbconvertBlockHandler),
        ],
    )
    allowed = ", ".join(sorted(_FILE_VALIDATORS)) or "(none)"
    server_app.log.info(
        "lockdown: /files allows %s (max %dMB), /nbconvert fully blocked",
        allowed,
        MAX_DOWNLOAD_SIZE // (1024 * 1024),
    )
