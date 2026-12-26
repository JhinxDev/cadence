"""Keep sign-in details and health-check noise out of the access log."""

import logging
import re
from urllib.parse import unquote_plus

_PARAM = re.compile(r"([?&])([^=&\s\"]*)=[^&\s\"]*")
_SECRET_NAMES = frozenset({"token", "t", "s", "p", "u", "apikey", "password"})
_QUIET_PATHS = ("/health", "/api/health")


def _hide(param: re.Match[str]) -> str:
    # The server decodes names before reading them, so "%74oken" is a token too
    if unquote_plus(param[2]).lower() not in _SECRET_NAMES:
        return param[0]
    return f"{param[1]}{param[2]}=***"


def redact_url(value: str) -> str:
    """Blank out Subsonic credentials and session tokens in a request path."""
    return _PARAM.sub(_hide, value)


class AccessLogFilter(logging.Filter):
    """Rewrite uvicorn access records before any handler sees them.

    Subsonic clients sign every request with ``u``, ``t`` and ``s``, and audio elements can only
    carry a session as ``?token=``. Both can be replayed, so neither may reach the log.
    """

    def filter(self, record: logging.LogRecord) -> bool:
        args = record.args
        if not isinstance(args, tuple) or len(args) < 5:
            return True
        path = str(args[2])
        if path.split("?", 1)[0] in _QUIET_PATHS and args[4] == 200:
            return False
        record.args = (args[0], args[1], redact_url(path), *args[3:])
        return True


def install_access_log_filter() -> None:
    access = logging.getLogger("uvicorn.access")
    if not any(isinstance(f, AccessLogFilter) for f in access.filters):
        access.addFilter(AccessLogFilter())
    # httpx logs full upstream URLs, including the Subsonic signature, at INFO level.
    logging.getLogger("httpx").setLevel(logging.WARNING)
