#!/bin/zsh -f
# Run from the copy of Android SDK Platform-Tools next to this file.
set -eu
cd "${0:A:h}"
adb="$PWD/platform-tools/adb"
if [[ ! -x "$adb" ]]; then
    print -u2 "请先把整个压缩包解压，再从解压后的文件夹双击启动。"
    exit 1
fi
if ! /usr/bin/codesign --verify --all-architectures --strict -R='anchor apple generic and certificate leaf[subject.OU] = "EQHXZ8M8AV"' "$adb"; then
    print -u2 "adb 的 Google 签名校验未通过，已停止启动。"
    exit 1
fi
# A viewer must use its own USB server, even when this shell normally targets a remote one.
unset ADB_SERVER_SOCKET ANDROID_ADB_SERVER_ADDRESS ANDROID_ADB_SERVER_PORT
print "正在启动主控端本机的 ADB 服务（127.0.0.1:5037）…"
"$adb" start-server
sleep 1
"$adb" devices -l
print
print "如未列出手机，请用数据线连接并开启 USB 调试。"
print "如果显示 unauthorized，请解锁手机，允许这台电脑调试，再双击本文件。"
print "状态为 device 时，回到被控端使用 uulan 转发。可关闭此窗口，重启电脑后重新双击即可。"
