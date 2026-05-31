"""Jupyter server config for the locked-down olympiad image.

Loaded by jupyter at startup. Wires in the custom ContentsManager and the
download-blocking server extension, disables terminals, and binds the server
to all interfaces on port 8888.

Token is supplied via JUPYTER_TOKEN env var; the entrypoint refuses to start
if it is unset, so this config does not need to enforce it again.
"""

import os

c = get_config()  # noqa: F821

# Bind
c.ServerApp.ip = "0.0.0.0"
c.ServerApp.port = 8888
c.ServerApp.open_browser = False
c.ServerApp.allow_root = False
c.ServerApp.root_dir = "/home/jovyan/work"

# Custom contents manager: refuses downloads of files >10MB
c.ServerApp.contents_manager_class = "lockdown.LockedContentsManager"

# Load the lockdown server extension (size-gates /files and /nbconvert routes)
c.ServerApp.jpserver_extensions = {
    "lockdown": True,
    "nbclassic": False,
    "jupyter_server_terminals": False,
}

# Disable terminals at the server level too (belt-and-braces with the extension flag)
c.ServerApp.terminals_enabled = False

# XSRF stays on (default)
# Disable trusting of downloaded files (default)

# Token comes from env var JUPYTER_TOKEN
# (jupyter server picks this up automatically; we do not override here)
