# Script untuk menjalankan web statis pembaca modul secara lokal
# Cara pakai: Klik kanan -> Run with PowerShell, atau jalankan .\start-web.ps1

$Port = 8080
$Root = Split-Path -Parent $MyInvocation.MyCommand.Path

Write-Host "Menjalankan Web Modul PostgreSQL di http://localhost:$Port/web/" -ForegroundColor Cyan
Write-Host "Tekan Ctrl+C untuk menghentikan server." -ForegroundColor Yellow

Start-Process "http://localhost:$Port/web/"

if (Get-Command python -ErrorAction SilentlyContinue) {
    Push-Location $Root
    python -m http.server $Port
    Pop-Location
} else {
    Write-Host "Python tidak ditemukan. Kamu tetap bisa membuka file web\index.html langsung di browser!" -ForegroundColor Green
}
