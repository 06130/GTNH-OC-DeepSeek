@echo off
rem setup.bat: 将 project/ 中的文件部署到 opencomputers/ 磁盘目录
rem 扫描 opencomputers/ 下所有不含 init.lua 且非 state 的子目录,
rem 将 project/hdd/* 复制进去。

setlocal enabledelayedexpansion
cd /d "%~dp0"

echo === GTNH-OpenOS-AI 部署 ===
echo.

set COUNT=0
for /d %%d in (opencomputers\*) do (
    if exist "%%d\init.lua" (
        echo   引导盘: %%d  (跳过)
    ) else (
        set name=%%~nxd
        if not "!name!"=="state" (
            echo   HDD/数据: %%d
            xcopy /E /Y /Q "project\hdd\*" "%%d\" >nul
            set /a COUNT+=1
        )
    )
)

echo.
if %COUNT%==0 (
    echo [提示] 未找到 HDD/数据盘目录。
    echo 模拟器首次启动时会自动创建数据盘目录。
    echo 之后再运行 setup.bat 即可。
) else (
    echo 部署完成, 已将 project\hdd\ 复制到 %COUNT% 个目录。
)
endlocal
