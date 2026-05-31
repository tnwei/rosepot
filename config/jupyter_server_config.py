"""Jupyter server config for the locked-down olympiad image.

Loaded by jupyter at startup. Disables terminals, binds to all interfaces
on port 8888, and loads the lockdown server extension.

Token is supplied via JUPYTER_TOKEN env var; the entrypoint refuses to start
if it is unset, so this config does not need to enforce it again.
"""

import os
import sys

# Make lockdown importable regardless of PYTHONPATH / su - behaviour
sys.path.insert(0, "/opt/lockdown")
from lockdown import LockdownContentsManager

c = get_config()  # noqa: F821

# Bind
c.ServerApp.ip = "0.0.0.0"
c.ServerApp.port = 8888
c.ServerApp.open_browser = False
c.ServerApp.allow_root = False
c.ServerApp.root_dir = "/home/jovyan/work"
c.ServerApp.contents_manager_class = LockdownContentsManager

# Disable the "Jupyter News" notification popup
c.LabApp.news_url = ""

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
