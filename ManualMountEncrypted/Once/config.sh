# 生成出的 once-*.sh 怎样找到 VeraCrypt，从而调用里面的挂载脚本。
# 这是相对 once-*.sh 自己所在目录的路径，不是相对本文件。
# 脚本留在 Once/output 里、VeraCrypt 在 Once 旁边：../../VeraCrypt
# 脚本直接放进 VeraCrypt 目录：.
# veraRel="../../VeraCrypt"
veraRel="./VeraCrypt"

# 生成默认。改完要重新生成，已经生成的 once-*.sh 不会跟着变。
# 多少天后过期。范围 1 到 3650。命令行 --days 可以覆盖这一项。
expireDays=15
# 自动生成的临时口令位数。范围 16 到 64。命令行 --digits 可以覆盖这一项。
# --manual 时由你自己输入临时口令，这一项和下面的 pinNumeric 都不用。
pinDigits=24
# 自动生成临时口令的字符种类。1=纯数字，0=字母数字（Crockford，不含易混的 I L O U）。
# 只能写 0 或 1。命令行没有对应开关。
pinNumeric=1
# 搜索时从每个起点往下看几层。1 只看该目录里的文件，3 再往下两层文件夹。范围 1 到 6。
# 先看脚本自己的目录，再往上找父目录，最后才看可移动盘。
searchDepth=3
# 生成出的 once-*.sh 是否保留注释。0=去掉注释（默认），1=保留。命令行 --comments 也会保留。
keepComments=0

# 对时网址，一行一家。不是 NTP，读的是 HTTPS 响应里的日期。
# 慢的就删掉或改成别的。至少留两家。前面加 # 就是停用。
timeUrl=https://www.baidu.com/
timeUrl=https://www.qq.com/
timeUrl=https://www.aliyun.com/
timeUrl=https://www.bing.com/
# timeUrl=https://www.cloudflare.com/
# 每一家最多等几秒，全部最多等几秒。两家已经对上就提前结束。
timeTimeout=3
timeWait=4
# 本机时钟已过期时是否粉碎。1=粉碎（默认，没网也能过期自毁），0=只停止不删（防本机被拨快误删）。
# 网络已过期一定会粉碎。
localExpireDestroy=1
# 本机已过期且上面为 1 时，是否优先于网络、立刻粉碎（不等对时）。1=立刻删（默认），0=先对网络再决定。
localExpirePriority=1
