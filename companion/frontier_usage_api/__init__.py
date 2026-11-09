"""Read-only local JSON companion for the Frontier Model Token Dashboard.

The companion never contacts a provider. It reads the dashboard's existing
cache file and exposes a deliberately small, allowlisted projection over
authenticated HTTPS for a single Scriptable widget.
"""

__version__ = "1.0.0"

SCHEMA_VERSION = 1
