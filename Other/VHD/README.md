# VHD

在 Linux 上打开 Windows 的 VHD。

把 `vhd.sh` 和 `vhd_lib.sh` 放到 VHD 同一目录，直接运行。脚本会找出旁边的 `.vhd` 并列出。

## 用法

```bash
# 脚本和 数据包.vhd 在同一目录时
sudo ./vhd.sh

# 也可以直接给路径。挂载目录默认是 /media/用户名/卷标
sudo ./vhd.sh ./数据包.vhd
sudo ./vhd.sh ./数据包.vhd /mnt/数据包

sudo ./vhd.sh umount
./vhd.sh status

# BitLocker 也可以先只接入，再到文件管理器里点加密卷解锁
sudo ./vhd.sh attach
```

同目录只有一个 `.vhd` 时直接用它。有多个时先列出，再选序号。

同目录没有 `.vhd`、命令行也没给路径时，才读取 `vhd.conf`。配置文件可以没有。

只读挂载加 `--ro`。密码每次输入，不写进文件。

## 依赖

```bash
sudo apt install qemu-utils dislocker
```
