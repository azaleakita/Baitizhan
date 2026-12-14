@echo off
chcp 65001 >nul
echo [1/2] 正在编译 Windows 原生 WinUI 3（完整版 - 内置人工智能导论 570 题）...
dotnet publish AIExamSlash.csproj -c Release -r win-x64 -p:Platform=x64 --self-contained true -o dist\AI题库百题斩_WinUI3_完整版
if %errorlevel% neq 0 (
    echo 编译失败，请确认已安装 .NET 8 SDK 和 Windows 10/11 SDK！
    pause
    exit /b 1
)
echo.
echo [2/2] 编译成功！输出目录：dist\AI题库百题斩_WinUI3_完整版\AIExamSlash.exe
pause
