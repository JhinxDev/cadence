"""How long a page waits. Whatever it stops waiting for carries on and is there next time."""

import asyncio
import math
from collections.abc import Iterator
from contextlib import contextmanager
from contextvars import ContextVar
from typing import Any

PAGE_SEC = 3.5  # The longest a page waits before it answers with what it has
PROGRAM_SEC = 2.0  # The longest a build that a page may be waiting for gives the program
_SPARE_SEC = 1.0  # What a page keeps back for making something of what did arrive

# None: nobody has said. Infinite: work that no page waits for
_deadline: ContextVar[float | None] = ContextVar("page_deadline", default=None)


@contextmanager
def page() -> Iterator[None]:
    """Everything made for one page shares one deadline, not one each."""
    if _deadline.get() is not None:
        yield
        return
    token = _deadline.set(asyncio.get_running_loop().time() + PAGE_SEC)
    try:
        yield
    finally:
        _deadline.reset(token)


def own_time() -> None:
    """For work that outlives its request: it takes as long as it takes."""
    _deadline.set(math.inf)


def time_left() -> float | None:
    """Seconds the page may still wait. None when there is no page to keep waiting."""
    deadline = _deadline.get()
    if deadline is None or deadline == math.inf:
        return None
    return max(0.0, deadline - asyncio.get_running_loop().time())


def program_patience() -> float | None:
    """How long to give the similar songs program before carrying on without it."""
    left = time_left()
    return None if left is None else max(0.1, min(PROGRAM_SEC, left - _SPARE_SEC))


async def soon(
    work: asyncio.Future[Any], *, spare: float = 0.0, at_least: float = 0.0
) -> Any | None:
    """What the work gives, or None once the page can't wait longer. The work isn't stopped.

    ``spare`` seconds of the page's time are kept for what comes after. ``at_least`` is waited
    for even when the page is out of time, enough for work that needs no lookups.
    """
    left = time_left()
    timeout = None if left is None else max(at_least, left - spare)
    done, _ = await asyncio.wait({work}, timeout=timeout)
    return work.result() if done else None
