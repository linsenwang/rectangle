"""离线复核普通目录同步。只在临时目录写入，diskutil 和 rsync 全部模拟。"""
import importlib.util
import io
import plistlib
import tempfile
import unittest
from contextlib import ExitStack, redirect_stdout
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch


HERE = Path(__file__).absolute().parent
spec = importlib.util.spec_from_file_location('sync_helper', HERE.parent / 'lib' / 'sync_folder.py')
helper = importlib.util.module_from_spec(spec)
spec.loader.exec_module(helper)
UUID = 'ABCDEF12-1234-4234-8234-0123456789AB'


class SyncFolderTests(unittest.TestCase):
    def setUp(self):
        stack = ExitStack()
        self.addCleanup(stack.close)
        use = stack.enter_context
        root = Path(use(tempfile.TemporaryDirectory(dir=HERE)))
        self.source = root / '课程 资料'
        self.source.mkdir()
        self.mount = root / 'Volumes' / '测试 卷'
        self.mount.mkdir(parents=True)
        self.folder = '课程/练习'
        self.args = ['--source', str(self.source), '--volume', UUID.lower(), '--folder', self.folder]
        self.info = dict(VolumeUUID=UUID, MountPoint=str(self.mount), Internal=False, WritableVolume=True)
        self.diskutil = use(patch.object(helper.subprocess, 'check_output', return_value=plistlib.dumps(self.info)))
        self.rsync = use(patch.object(helper.subprocess, 'run'))
        use(patch.object(helper.subprocess, 'Popen', side_effect=AssertionError('不能启动外部进程')))
        use(patch.object(helper, 'VOLUMES_ROOT', self.mount.parent))
        self.is_mount = use(patch.object(Path, 'is_mount', return_value=True))

        # 本机源目录和模拟卷使用不同的设备号。其他元数据和目录、文件锁均走临时目录。
        self.devices = {self.source: -1}
        real_stat = Path.stat

        def stat(path, *args, **kwargs):
            data = real_stat(path, *args, **kwargs)
            if path in self.devices:
                return SimpleNamespace(st_mode=data.st_mode, st_dev=self.devices[path])
            return data

        use(patch.object(Path, 'stat', stat))
        use(redirect_stdout(io.StringIO()))

    def test_mount_and_original_cli(self):
        for extra in ([], ['--mount', str(self.mount)]):
            with self.subTest(extra=extra):
                self.rsync.reset_mock()
                helper.main(self.args + extra)
                self.diskutil.assert_called_with(['/usr/sbin/diskutil', 'info', '-plist', UUID], timeout=8)
                self.rsync.assert_called_once()
                args, kwargs = self.rsync.call_args
                command = args[0]
                self.assertTrue(kwargs['check'])
                self.assertIn('-aH', command)
                self.assertIn('--checksum', command)
                self.assertIn('--backup', command)
                self.assertNotIn('--delete', command)
                self.assertEqual(command[-3:], ['--', str(self.source) + '/', str(self.mount / self.folder) + '/'])
                history = self.mount / '.sync-history' / self.folder
                self.assertTrue((history / '.lock').is_file())
                self.assertTrue(any(arg.startswith('--backup-dir=' + str(history) + '/') for arg in command))

    def test_reject_changed_mount_before_access(self):
        with self.assertRaisesRegex(OSError, '挂载点'):
            helper.main(self.args + ['--mount', str(self.mount.with_name('原挂载点'))])
        self.is_mount.assert_not_called()
        self.rsync.assert_not_called()
        self.assertEqual(list(self.mount.iterdir()), [])

    def test_mount_does_not_replace_volume_checks(self):
        for change in (dict(VolumeUUID='OTHER'), dict(Internal=True), dict(WritableVolume=False)):
            with self.subTest(change=change), self.assertRaises(OSError):
                self.diskutil.return_value = plistlib.dumps(dict(self.info, **change))
                helper.sync(self.source, UUID, self.folder, self.mount)
        self.diskutil.return_value = plistlib.dumps(self.info)
        self.is_mount.return_value = False
        with self.assertRaises(OSError):
            helper.sync(self.source, UUID, self.folder, self.mount)
        self.rsync.assert_not_called()
        self.assertEqual(list(self.mount.iterdir()), [])

    def test_reject_invalid_paths_before_volume_lookup(self):
        for folder in ('', '/目标', '../资料', '.sync-history', '.SYNC-HISTORY/资料', './.Sync-History/资料'):
            with self.subTest(folder=folder), self.assertRaises(ValueError):
                helper.sync(self.source, UUID, folder)
        # 不访问真实根目录，只模拟以 .. 结尾的源路径最终解析到了根目录。
        with patch.object(Path, 'resolve', return_value=Path('/')), self.assertRaises(ValueError):
            helper.sync(self.source / '..', UUID, self.folder)
        self.diskutil.assert_not_called()
        self.rsync.assert_not_called()

    def test_reject_overlapping_or_linked_directories(self):
        link = self.mount / '课程'
        link.symlink_to(self.source, target_is_directory=True)
        with self.assertRaises(OSError):
            helper.sync(self.source, UUID, self.folder)
        with self.assertRaises(ValueError):
            helper.sync(link, UUID, '其他')
        self.devices.clear()
        with self.assertRaises(ValueError):
            helper.sync(self.source, UUID, '其他')
        self.rsync.assert_not_called()
        self.assertEqual(list(self.source.iterdir()), [])

    def test_device_change_before_write(self):
        def swap_device(lock, flags):
            self.assertEqual(flags, helper.fcntl.LOCK_EX | helper.fcntl.LOCK_NB)
            self.devices[self.mount / self.folder] = -2

        with patch.object(helper.fcntl, 'flock', side_effect=swap_device), self.assertRaisesRegex(OSError, '写入前'):
            helper.sync(self.source, UUID, self.folder, self.mount)
        self.rsync.assert_not_called()


if __name__ == '__main__':
    unittest.main()
