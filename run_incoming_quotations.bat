@echo off
set "PROJECT_DIR=C:\Bells_AgenticAI_Specalist_Aug2026_Dec2026\PortfolioPresentationSubmission\Capstone Project\ktseafdlotus_capstoneproject"
set "LOG=%PROJECT_DIR%\app\scheduler\checkforincomingquotationingoogledrive.log"

>>"%LOG%" echo ==== Batch started %date% %time% ====
cd /d "%PROJECT_DIR%" >>"%LOG%" 2>&1
>>"%LOG%" echo Working directory: %CD%
"%PROJECT_DIR%\.venv\Scripts\python.exe" "%PROJECT_DIR%\app\scheduler\checkforincomingquotationingoogledrive" >>"%LOG%" 2>&1
set "RC=%ERRORLEVEL%"
>>"%LOG%" echo ==== Python exited with code %RC% at %date% %time% ====
exit /b %RC%