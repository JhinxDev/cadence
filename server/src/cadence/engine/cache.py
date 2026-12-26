"""Small helpers that keep one computation from running twice."""

import asyncio
from collections.abc import Awaitable, Callable, Hashable
from typing import Any


class SingleFlight:
    """Callers asking for the same thing at the same time share one running computation.

    The work is never cancelled when one caller leaves or when newer data makes it outdated:
    other callers may still be waiting for it.
    """

    def __init__(self) -> None:
        self._running: dict[Hashable, asyncio.Task[Any]] = {}

    def start(self, key: Hashable, work: Callable[[], Awaitable[Any]]) -> asyncio.Task[Any]:
        running = self._running.get(key)
        if running is not None and not running.done():
            return running

        async def _run() -> Any:
            return await work()

        task = asyncio.create_task(_run())
        self._running[key] = task

        def _done(finished: asyncio.Task[Any]) -> None:
            if self._running.get(key) is finished:
                del self._running[key]
            if not finished.cancelled():
                finished.exception()  # Marks it as seen; waiting callers still get it raised

        task.add_done_callback(_done)
        return task

    async def run(self, key: Hashable, work: Callable[[], Awaitable[Any]]) -> Any:
        return await asyncio.shield(self.start(key, work))

    async def aclose(self) -> None:
        tasks = [t for t in self._running.values() if not t.done()]
        for task in tasks:
            task.cancel()
        await asyncio.gather(*tasks, return_exceptions=True)
        self._running.clear()
