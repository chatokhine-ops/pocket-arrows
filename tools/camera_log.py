"""Capture an iPhone's traffic over the cable and list what DJI Mimo told the camera."""
import os, signal, subprocess, sys, time


def crc8(data, c=0x77):
    for b in data:
        c ^= b
        for _ in range(8):
            c = (c >> 1) ^ 0x8C if c & 1 else c >> 1
    return c


def crc16(data, c=0x3692):
    for b in data:
        c ^= b
        for _ in range(8):
            c = (c >> 1) ^ 0x8408 if c & 1 else c >> 1
    return c


def frames(buf):
    """Every checksum-valid DUML frame, in order. The capture stores each packet in one piece."""
    i = buf.find(b"\x55")
    while i >= 0 and i + 13 <= len(buf):
        total = buf[i + 1] | (buf[i + 2] & 3) << 8
        f = buf[i:i + total]
        if (buf[i + 2] >> 2 == 1 and total >= 13 and len(f) == total and crc8(f[:3]) == f[3]
                and crc16(f[:-2]) == f[-2] | f[-1] << 8):
            yield f
            i = buf.find(b"\x55", i + total)
        else:
            i = buf.find(b"\x55", i + 1)


# Constant traffic that is no setting: joystick, position, acknowledgements of the stream.
NOISE = {(0x04, 0x01), (0x04, 0x05), (0x04, 0x27)}
# Only these groups are shown with their content. Wi-Fi names and passwords travel in others.
SHOWN = {0x00, 0x02, 0x04}


def report(buf):
    """What the app told the camera, in order: every distinct command once, with its count."""
    seen, total = {}, 0
    for f in frames(buf):
        total += 1
        key = (f[9], f[10])
        if f[4] != 0x02 or key in NOISE:
            continue
        data = f[11:-2]
        text = f"{f[9]:02X}/{f[10]:02X} to={f[5]:02X} flags={f[8]:02X} "
        if f[9] in SHOWN and len(data) <= 80:
            text += data.hex(" ") or "-"
        else:
            text += f"({len(data)} bytes, not shown)"
        seen.setdefault(text, []).append(total)
    lines = []
    for text, at in seen.items():
        places = " ".join(map(str, at[:8])) + (" …" if len(at) > 8 else "")
        lines.append(f"x{len(at)} {text}   @{places}")
    return total, lines


def main(folder):
    path = os.path.join(folder, "capture.pcapng")
    errors = open(os.path.join(folder, "errors.txt"), "w+")
    run = subprocess.Popen([sys.executable, "-m", "pymobiledevice3", "pcap", "--out", path],
                           stdout=subprocess.DEVNULL, stderr=errors, stdin=subprocess.DEVNULL)
    for _ in range(30):
        time.sleep(1)
        if run.poll() is not None or (os.path.exists(path) and os.path.getsize(path) > 2000):
            break
    if run.poll() is not None or not os.path.exists(path):
        errors.seek(0)
        print("\nЗапись не началась. Пришлите этот текст:\n" + errors.read()[-1500:])
        run.poll() is None and run.kill()
        return 1
    print("\n=== ЗАПИСЬ ИДЁТ ===")
    print("В Mimo, с паузой три секунды между нажатиями:")
    print("  1. Выключите звуки камеры.")
    print("  2. Включите звуки камеры.")
    print("  3. Снова выключите звуки камеры.")
    print("  4. Если в Mimo есть выключение камеры, нажмите его последним.")
    input("Потом вернитесь сюда и нажмите Enter: ")
    run.send_signal(signal.SIGINT)
    try:
        run.wait(10)
    except subprocess.TimeoutExpired:
        run.kill()
    with open(path, "rb") as f:
        total, lines = report(f.read())
    target = os.path.expanduser("~/Desktop/camera-log.txt")
    body = f"DUML frames: {total}, commands: {len(lines)}\n" + "\n".join(lines[:600]) + "\n"
    with open(target, "w") as f:
        f.write(body)
    print("\n" + "\n".join(body.splitlines()[:12]))
    print("\nГотово. Файл camera-log.txt лежит на рабочем столе. Пришлите его в чат.")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1]))
