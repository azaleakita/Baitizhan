@echo off
chcp 65001 >nul
echo [1/2] 正在编译 Windows 原生 WinUI 3（全科空白版 - 零内置题库，适合分享）...
dotnet publish AIExamSlash.csproj -c Release -r win-x64 -p:Platform=x64 -p:DefineConstants=BLANK_EDITION --self-contained true -o dist\百题斩_WinUI3_全科空白版
if %errorlevel% neq 0 (
    echo 编译失败，请确认已安装 .NET 8 SDK 和 Windows 10/11 SDK！
    pause
    exit /b 1
)
echo.
echo [2/2] 编译成功！输出目录：dist\百题斩_WinUI3_全科空白版\AIExamSlash.exe
pause
