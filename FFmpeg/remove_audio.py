import os
import fnmatch
import subprocess
import tempfile
import time

# 使用示例
# 替换为你的目录路径
directory = '.'

def find_video_files(directory, extensions=None):
    if extensions is None:
        extensions = ['*.mp4', '*.avi', '*.mov', '*.mkv', '*.flv', '*.wmv']
    video_files = []
    for root, dirs, files in os.walk(directory):
        for extension in extensions:
            for filename in fnmatch.filter(files, extension):
                video_files.append(os.path.join(root, filename))
    return video_files

def media_duration(path):
    try:
        out = subprocess.check_output(
            [
                'ffprobe', '-v', 'error',
                '-show_entries', 'format=duration',
                '-of', 'default=noprint_wrappers=1:nokey=1',
                path,
            ],
            text=True,
        ).strip()
        return float(out)
    except (subprocess.CalledProcessError, ValueError):
        return 0.0


def draw_bar(pct, now, total, label):
    width = 28
    pct = max(0, min(100, int(pct)))
    filled = pct * width // 100
    bar = '=' * filled + ('>' if 0 < filled < width and pct < 100 else '')
    bar = bar.ljust(width)
    clock = lambda s: f'{int(s) // 60:02d}:{int(s) % 60:02d}'
    if total > 0:
        print(f'\r{label} [{bar}] {pct:3d}%  {clock(now)} / {clock(total)}', end='', flush=True)
    else:
        print(f'\r{label} [{bar}]  {clock(now)}', end='', flush=True)


def remove_audio_from_video(input_file, output_file):
    duration = media_duration(input_file)
    with tempfile.NamedTemporaryFile(prefix='ffprog-', delete=False) as tmp:
        prog = tmp.name
    command = [
        'ffmpeg', '-nostdin', '-hide_banner', '-nostats', '-progress', prog,
        '-i', input_file,
        '-c:v', 'copy',
        '-an',
        output_file,
    ]
    proc = subprocess.Popen(command, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
    try:
        while proc.poll() is None:
            us = 0
            try:
                with open(prog, encoding='utf-8', errors='replace') as fh:
                    for line in fh:
                        if line.startswith('out_time_us='):
                            us = int(line.split('=', 1)[1] or 0)
            except OSError:
                pass
            now = us / 1_000_000
            pct = 0 if duration <= 0 else min(99, int(100 * now / duration))
            draw_bar(pct, now, duration, '去音轨')
            time.sleep(0.2)
        rc = proc.wait()
        err = proc.stderr.read().decode('utf-8', 'replace') if proc.stderr else ''
    finally:
        try:
            os.remove(prog)
        except OSError:
            pass
    if rc != 0:
        print()
        raise subprocess.CalledProcessError(rc, command, stderr=err)
    draw_bar(100, duration if duration > 0 else now, duration, '去音轨')
    print()

video_files = find_video_files(directory)

for video in video_files:
    output_file = f'output-{os.path.basename(video)}'
    output_path = os.path.join(os.path.dirname(video), output_file)
    print(f'Processing: {video} -> {output_path}')
    remove_audio_from_video(video, output_path)
    print(f'Processed: {video} -> {output_path}')

