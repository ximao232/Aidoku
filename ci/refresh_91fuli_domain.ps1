param(
    [string]$Adb = 'D:\[A]l雷电模拟器\leidian\LDPlayer9\adb.exe',
    [string]$Serial = 'emulator-5554'
)
# 91福利域名刷新脚本：启动 App（雷电模拟器，已 root）→ 读它自己解析出来的 API 域名 → 写回两个源 JSON
$pkg = 'user.k9qq.processor.bh1.bridge'
$dir = 'D:\[A]逆向破解实践\Aidoku'
& $Adb -s $Serial shell am force-stop $pkg
& $Adb -s $Serial shell monkey -p $pkg -c android.intent.category.LAUNCHER 1 2>$null | Out-Null
Start-Sleep 7
$xml = (& $Adb -s $Serial shell "su -c 'cat /data/data/$pkg/shared_prefs/domain_resolver_prefs.xml'") -join "`n"
if ($xml -notmatch 'name="api_base_url"[^>]*>([^<]+)<') {
    Write-Host '未读到 api_base_url，请确认模拟器已启动且 App 能联网'
    exit 1
}
$new = $Matches[1].Trim()
Write-Host "new base = $new"
foreach ($f in @('91fuli_manga.json', '91fuli_video.json')) {
    $p = Join-Path $dir $f
    $s = Get-Content -LiteralPath $p -Raw -Encoding UTF8
    $m = [regex]::Match($s, 'var MG91_BASE = "([^"]+)"')
    if ($m.Success) {
        $old = $m.Groups[1].Value
        if ($old -ne $new) {
            $s = $s.Replace($old, $new)
            [IO.File]::WriteAllText($p, $s, [Text.UTF8Encoding]::new($false))
            Write-Host "$f : $old -> $new"
        } else {
            Write-Host "$f : unchanged"
        }
    }
}
