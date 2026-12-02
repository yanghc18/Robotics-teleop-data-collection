#!/usr/bin/env python3
"""T1 RealSense check inside the container: enumerate, stream each camera alone, then all together, plus D435i IMU.

  LD_LIBRARY_PATH=/opt/librealsense-rsusb/lib PYTHONPATH=/opt/librealsense-rsusb/py python3 rs_stream_check.py [--secs 20]
Pass criteria: every camera is listed, ~30 fps, metadata supported, no gaps over 50 ms after the first second.
"""
import argparse
import threading
import time

import pyrealsense2 as rs

MD = {"frame_timestamp": rs.frame_metadata_value.frame_timestamp,
      "sensor_timestamp": rs.frame_metadata_value.sensor_timestamp,
      "time_of_arrival": rs.frame_metadata_value.time_of_arrival,
      "actual_fps": rs.frame_metadata_value.actual_fps}
STREAMS = [(rs.stream.depth, 848, 480, rs.format.z16, 30), (rs.stream.color, 848, 480, rs.format.rgb8, 30)]


def info(dev, key):
    return dev.get_info(key) if dev.supports(key) else "n/a"


def stream(ctx, serial, secs, results):
    cfg = rs.config()
    cfg.enable_device(serial)
    for s in STREAMS:
        cfg.enable_stream(*s)
    pipe = rs.pipeline(ctx)
    try:
        pipe.start(cfg)
    except Exception as e:
        results[serial] = f"START FAIL: {e}"
        return
    count, last, gaps, md_ok, domain = {}, {}, 0, {}, {}
    t_start = time.time()
    t_steady = None
    try:
        while time.time() - t_start < secs:
            for f in pipe.wait_for_frames(3000):
                name = f.get_profile().stream_name()
                if t_steady is None and time.time() - t_start > 1.0:
                    t_steady, count, md_ok = time.time(), {}, {}
                count[name] = count.get(name, 0) + 1
                for key, m in MD.items():
                    md_ok[f"{name}.{key}"] = md_ok.get(f"{name}.{key}", 0) + int(f.supports_frame_metadata(m))
                domain[name] = str(f.get_frame_timestamp_domain())
                ts = f.get_timestamp()
                if t_steady and name in last and ts - last[name] > 50.0:
                    gaps += 1
                last[name] = ts
        t_end = time.time()
    except Exception as e:
        results[serial] = f"WAIT FAIL: {e}"
        return
    finally:
        pipe.stop()
    el = t_end - (t_steady or t_start)
    total = sum(count.values()) // max(len(count), 1)
    results[serial] = dict(fps={k: round(v / el, 1) for k, v in count.items()}, gaps_over_50ms=gaps,
                           metadata_frames_supported={k: f"{v}/{total}" for k, v in md_ok.items()}, ts_domain=domain)


def imu(ctx, serial, secs=4):
    cfg = rs.config()
    cfg.enable_device(serial)
    cfg.enable_stream(rs.stream.accel)
    cfg.enable_stream(rs.stream.gyro)
    pipe = rs.pipeline(ctx)
    pipe.start(cfg)
    n, t0 = {}, time.time()
    while time.time() - t0 < secs:
        for f in pipe.wait_for_frames(3000):
            name = f.get_profile().stream_name()
            n[name] = n.get(name, 0) + 1
    pipe.stop()
    return {k: round(v / (time.time() - t0), 1) for k, v in n.items()}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--secs", type=int, default=20)
    secs = ap.parse_args().secs

    ctx = rs.context()
    devs = [(info(d, rs.camera_info.name), info(d, rs.camera_info.serial_number)) for d in ctx.query_devices()]
    print(f"pyrealsense2 {getattr(rs, '__version__', '?')}, {len(devs)} device(s)")
    for d in ctx.query_devices():
        print(" ", info(d, rs.camera_info.name), info(d, rs.camera_info.serial_number),
              "fw", info(d, rs.camera_info.firmware_version), "usb", info(d, rs.camera_info.usb_type_descriptor),
              "port", info(d, rs.camera_info.physical_port))

    print(f"\n== each camera alone, {secs} s ==")
    for name, serial in devs:
        res = {}
        stream(ctx, serial, secs, res)
        print(" ", name, serial, res[serial])

    print(f"\n== all cameras together, {secs} s ==")
    res = {}
    threads = [threading.Thread(target=stream, args=(ctx, s, secs, res)) for _, s in devs]
    [t.start() for t in threads]
    [t.join() for t in threads]
    for name, serial in devs:
        print(" ", name, serial, res.get(serial))

    for name, serial in devs:
        if "435" in name:
            print(f"\n== IMU {name} {serial} ==")
            print(" ", imu(ctx, serial))


if __name__ == "__main__":
    main()
