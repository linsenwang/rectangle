# coding: utf-8
"""把本机文件夹增量复制到指定的外置卷，保留原文件和被替换的旧版本。"""
import argparse
import fcntl
import os
import plistlib
import subprocess
import time
from pathlib import Path
from uuid import UUID, uuid4

VOLUMES_ROOT = Path('/Volumes')
HISTORY_DIR = '.sync-history'


def sync(source, volume, folder, expected_mount=None):
    """用 UUID 再次检查挂载点。按链接本身复制，不跟随外部媒体库。"""
    volume = str(UUID(volume)).upper()
    relative = Path(folder)
    if (not relative.parts or relative.is_absolute() or '..' in relative.parts
            or relative.parts[0].casefold() == HISTORY_DIR):
        raise ValueError('请指定卷内的相对目录')
    if not source.is_absolute() or source.is_symlink() or not source.is_dir():
        raise ValueError('源目录不可用')
    resolved_source = source.resolve()
    if resolved_source == Path('/'):
        raise ValueError('源目录不可用')
    raw = subprocess.check_output(['/usr/sbin/diskutil', 'info', '-plist', volume], timeout=8)
    info = plistlib.loads(raw)
    mount = Path(info.get('MountPoint') or '/')
    if expected_mount is not None and mount != Path(expected_mount):
        raise OSError('外置卷挂载点已变化')
    if (info.get('VolumeUUID') != volume or info.get('Internal') is not False
            or not info.get('WritableVolume') or mount.parent != VOLUMES_ROOT
            or mount.is_symlink() or not mount.is_mount()):
        raise OSError('外置卷不可用')
    dev = mount.stat().st_dev
    if source.stat().st_dev == dev or resolved_source in mount.parents:
        raise ValueError('源目录和目标卷不能重叠')

    def directory(path):
        """拒绝链接跳转和嵌套挂载。"""
        current = mount
        for part in path.parts:
            current /= part
            if current.is_symlink():
                raise OSError('拒绝写入符号链接')
            current.mkdir(mode=0o700, exist_ok=True)
            if current.stat().st_dev != dev:
                raise OSError('目标卷已变化')
        return current

    target = directory(relative)
    versions = directory(Path(HISTORY_DIR) / relative)
    version = time.strftime('%Y%m%d-%H%M%S-') + uuid4().hex[:12]
    with open(versions / '.lock', 'a', opener=lambda p, f: os.open(p, f | os.O_NOFOLLOW, 0o600)) as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        if target.stat().st_dev != dev or versions.stat().st_dev != dev:
            raise OSError('写入前外置卷已变化')
        subprocess.run(['/opt/homebrew/bin/rsync', '-aH', '--checksum', '--backup',
                        '--backup-dir=' + str(versions / version), '--',
                        str(source) + '/', str(target) + '/'], check=True)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--source', type=Path, required=True)
    parser.add_argument('--volume', required=True)
    parser.add_argument('--folder', required=True)
    parser.add_argument('--mount', type=Path, help='发起同步时观察到的挂载点')
    args = parser.parse_args(argv)
    sync(args.source, args.volume, args.folder, args.mount)
    print('增量复制完成')


if __name__ == '__main__':
    main()
