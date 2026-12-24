import math

from manus_bridge.glove_convert import ergonomics_to_angles, normalize_side


def test_degrees_to_radians():
    names, angles = ergonomics_to_angles(['IndexMCPStretch', 'ThumbSpread'], [90.0, -45.0])
    assert names == ['IndexMCPStretch', 'ThumbSpread']
    assert math.isclose(angles[0], math.pi / 2)
    assert math.isclose(angles[1], -math.pi / 4)


def test_radians_passthrough():
    _, angles = ergonomics_to_angles(['a'], [1.5], unit='rad')
    assert angles == [1.5]


def test_non_finite_values_are_skipped():
    names, angles = ergonomics_to_angles(['a', 'b', 'c'], [float('nan'), 10.0, float('inf')])
    assert names == ['b'] and len(angles) == 1


def test_side_names():
    assert normalize_side('Left') == 'left'
    assert normalize_side(' RIGHT ') == 'right'
    assert normalize_side('Invalid') is None
