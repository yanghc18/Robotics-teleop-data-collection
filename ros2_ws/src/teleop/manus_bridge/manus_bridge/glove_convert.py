"""Manus ergonomics (SDK values, degrees) -> HandSkeleton fields (radians)."""

import math

SIDES = ('left', 'right')


def normalize_side(side):
    """'Left' / 'right' / 'LEFT' -> 'left' | 'right', anything else -> None."""
    s = str(side).strip().lower()
    return s if s in SIDES else None


def ergonomics_to_angles(types, values, unit='deg'):
    """Return (names, radians), skipping non-finite values."""
    scale = math.pi / 180.0 if unit == 'deg' else 1.0
    names, angles = [], []
    for t, v in zip(types, values):
        if math.isfinite(v):
            names.append(t)
            angles.append(float(v) * scale)
    return names, angles
