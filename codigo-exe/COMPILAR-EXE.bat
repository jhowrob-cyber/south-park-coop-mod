@echo off
rem Gera o MODO-COOP.exe a partir do ModoCoop.cs, com o compilador do Windows.
cd /d "%~dp0"
"%WINDIR%\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo /target:winexe /win32icon:..\mod\icone.ico /out:..\mod\MODO-COOP.exe /r:System.Windows.Forms.dll ModoCoop.cs
if errorlevel 1 (echo Nao consegui gerar o MODO-COOP.exe.) else (echo Pronto: MODO-COOP.exe esta na pasta mod.)
if "%1"=="" pause