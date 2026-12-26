"""One listening level for every song."""

import math
from typing import Any

TARGET_LUFS = -14.0
_REPLAY_GAIN_LUFS = -18.0
_PEAK_CEILING_DB = -1.0
_MAX_CUT_DB, _MAX_BOOST_DB = -15.0, 9.0


def level_change(integrated_lufs: float, true_peak_db: float | None) -> float:
    """The volume change towards the shared level. Boosts stop before the peak would clip."""
    gain = TARGET_LUFS - integrated_lufs
    if gain > 0 and true_peak_db is not None:
        gain = min(gain, max(0.0, _PEAK_CEILING_DB - true_peak_db))
    return round(min(_MAX_BOOST_DB, max(_MAX_CUT_DB, gain)), 1)


def gain_from_tags(tags: dict[str, Any] | None) -> float | None:
    """Use ReplayGain tags when the file already has them."""
    if not tags or not tags.get("trackGain"):
        return None
    peak = float(tags.get("trackPeak") or 0.0)
    peak_db = 20 * math.log10(peak) if peak > 0 else None
    return level_change(_REPLAY_GAIN_LUFS - float(tags["trackGain"]), peak_db)
