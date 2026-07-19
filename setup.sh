#!/usr/bin/env bash
# setup.sh: 将 project/ 中的文件部署到 opencomputers/ 磁盘

set -e
cd "$(dirname "$0")"

echo "=== GTNH-OpenOS-AI 部署 ==="
echo

count=0
for d in opencomputers/*/; do
    name=$(basename "$d")
    [ "$name" = "state" ] && continue
    if [ -f "$d/init.lua" ]; then
        echo "  引导盘: $d"
        continue
    fi
    echo "  → $d"
    cp -r project/hdd/* "$d/"
    ((count++))
done

echo
if [ $count -eq 0 ]; then
    echo "[提示] 没有找到 HDD/数据盘目录。模拟器首次启动时会自动创建。"
else
    echo "部署完成, 已将项目文件复制到 $count 个磁盘目录。"
fi
