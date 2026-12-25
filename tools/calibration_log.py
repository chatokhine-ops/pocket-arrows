"""Capture an iPhone's traffic over the cable and list the DJI gimbal commands in it."""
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


def report(buf):
    """Gimbal commands (set 04) both ways, without the constant position and joystick stream."""
    lines, last, count, total = [], None, 0, 0
    for f in frames(buf):
        total += 1
        if f[9] != 0x04 or f[10] in (0x01, 0x05, 0x27):
            continue
        way = "app->cam" if f[4] == 0x02 else "cam->app"
        text = f"{way} from={f[4]:02X} to={f[5]:02X} flags={f[8]:02X} cmd=04/{f[10]:02X} data={f[11:-2].hex(' ')}"
        if text == last:
            count += 1
            continue
        if count:
            lines.append(f"   … same {count} more")
        lines.append(text)
        last, count = text, 0
    if count:
        lines.append(f"   … same {count} more")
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
    print("Теперь в Mimo нажмите Gimbal Auto Calibration и дождитесь конца калибровки.")
    input("Потом вернитесь сюда и нажмите Enter: ")
    run.send_signal(signal.SIGINT)
    try:
        run.wait(10)
    except subprocess.TimeoutExpired:
        run.kill()
    with open(path, "rb") as f:
        total, lines = report(f.read())
    target = os.path.expanduser("~/Desktop/calibration-log.txt")
    body = f"DUML frames: {total}, gimbal lines: {len(lines)}\n" + "\n".join(lines[:400]) + "\n"
    with open(target, "w") as f:
        f.write(body)
    print("\n" + "\n".join(body.splitlines()[:40]))
    print("\nГотово. Файл calibration-log.txt лежит на рабочем столе. Пришлите его в чат.")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1]))
