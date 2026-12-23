#!/bin/bash
cd "$(dirname "$0")"
./build.sh
STATUS=$?
echo ""
if [ $STATUS -eq 0 ]; then
  echo "Build xong. Đang mở VDH Snap..."
  open "VDH Snap.app"
else
  echo "BUILD LỖI. Chụp màn hình cửa sổ này hoặc gửi file build-log.txt trong cùng thư mục."
fi
echo ""
read -n 1 -s -r -p "Bấm phím bất kỳ để đóng cửa sổ này..."
