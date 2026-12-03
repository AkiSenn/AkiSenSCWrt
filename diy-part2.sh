#!/bin/bash
#
# diy-part2.sh — AkiSenSCWrt v2 (CMCC RAX3000M eMMC / ImmortalWrt 24.10)
# 在 feeds install 之后、make defconfig 之前执行。
# 负责注入：EasyTier 源码、满血硬件加速（PPE + WED）、iPhone 穿墙 WiFi 参数、
# 轻量 ksmbd、精简版 wechatpush（关闭流量记录）、透明代理 sysctl。
#
set -e

echo "======================================================"
echo " AkiSenSCWrt v2 DIY part2"
echo "======================================================"

OPENWRT_DIR="$(pwd)"
echo ">>> 工作目录: ${OPENWRT_DIR}"

OVERLAY="${OPENWRT_DIR}/package/base-files/files"
mkdir -p "${OVERLAY}/etc/uci-defaults"
mkdir -p "${OVERLAY}/etc/sysctl.d"

# ---------------------------------------------------------------
# 1. 克隆第三方包源码进 package/ 目录
# ---------------------------------------------------------------
clone_pkg() {
    _name="$1"; _dest="$2"; _branch="$3"; shift 3
    _target="${OPENWRT_DIR}/package/${_dest}"
    rm -rf "${_target}"
    for _repo in "$@"; do
        echo "    ${_name}: 尝试 ${_repo} (${_branch})"
        if git clone --depth=1 -b "${_branch}" "${_repo}" "${_target}" 2>/dev/null; then
            echo "    [OK] ${_name}"
            rm -rf "${_target}/.github"
            return 0
        fi
        rm -rf "${_target}"
        if git clone --depth=1 "${_repo}" "${_target}" 2>/dev/null; then
            echo "    [OK] ${_name}（默认分支）"
            rm -rf "${_target}/.github"
            return 0
        fi
        rm -rf "${_target}"
    done
    echo "    [失败] ${_name} —— 固件中将不含此功能"
    return 1
}

echo ">>> 检查/克隆第三方包源码..."

# OpenClash：优先使用官方 luci feed 内置版本，避免同名包冲突
if [ -d "${OPENWRT_DIR}/feeds/luci/applications/luci-app-openclash" ]; then
    echo "    [OK] OpenClash 由官方 luci feed 提供（不自行克隆，避免同名包冲突）"
else
    echo "    [!!] 官方 feed 里没有 luci-app-openclash，退回自行克隆"
    clone_pkg "OpenClash" "luci-app-openclash" "${OPENCLASH_BRANCH:-master}" \
        "https://github.com/vernesong/OpenClash.git" \
        "https://gitee.com/vernesong/OpenClash.git" || true
fi

# EasyTier（异地组网）—— 官方 feed 没有，自行拉取
clone_pkg "EasyTier" "luci-app-easytier" "main" \
    "https://github.com/EasyTier/luci-app-easytier.git" || true

# Vantage 主题（官方 feed 没有，自行拉取）
clone_pkg "Vantage" "luci-theme-vantage" "main" \
    "https://github.com/anothaDev/luci-theme-vantage.git" || true

# ---------------------------------------------------------------
# 1.5 预置 OpenClash Meta 内核 (mihomo v1.19.32 linux-arm64)
# ---------------------------------------------------------------
MIHOMO_VER="${MIHOMO_VER:-v1.19.32}"
MIHOMO_URL="https://github.com/MetaCubeX/mihomo/releases/download/${MIHOMO_VER}/mihomo-linux-arm64-${MIHOMO_VER}.gz"
MIHOMO_SHA256="9dd862e28b46ff7d775f169cceebc28deccaa0a9e804237d421cd2571e0caba0"
CLASH_CORE_DIR="${OVERLAY}/etc/openclash/core"
mkdir -p "${CLASH_CORE_DIR}"
echo ">>> 预置 OpenClash mihomo 内核 (${MIHOMO_VER})..."
TMP_MIHOMO="$(mktemp)"
if curl -fsSL --retry 3 --connect-timeout 20 "${MIHOMO_URL}" -o "${TMP_MIHOMO}"; then
    if [ "${MIHOMO_VER}" = "v1.19.32" ]; then
        actual_sha="$(sha256sum "${TMP_MIHOMO}" | awk '{print $1}')"
        if [ "${actual_sha}" != "${MIHOMO_SHA256}" ]; then
            echo "    [!!] mihomo SHA256 校验失败: ${actual_sha}"
            rm -f "${TMP_MIHOMO}"
            exit 1
        fi
    fi
    gzip -dc "${TMP_MIHOMO}" > "${CLASH_CORE_DIR}/clash_meta"
    chmod 0755 "${CLASH_CORE_DIR}/clash_meta"
    rm -f "${TMP_MIHOMO}"
    echo "    [OK] 已预置 ${CLASH_CORE_DIR}/clash_meta ($(du -h "${CLASH_CORE_DIR}/clash_meta" | awk '{print $1}'))"
else
    rm -f "${TMP_MIHOMO}"
    echo "    [!!] mihomo 下载失败（请检查网络/代理），固件中将不含预置内核"
fi

# ---------------------------------------------------------------
# 2. 首次启动默认配置（uci-defaults，只跑一次，之后可自由修改）
# ---------------------------------------------------------------
WIFI_KEY_VAL="${WIFI_PASSWORD:-12345678}"
printf '%s' "${WIFI_KEY_VAL}" > "${OVERLAY}/etc/akisen-wifi-key"
chmod 0600 "${OVERLAY}/etc/akisen-wifi-key"

cat > "${OVERLAY}/etc/uci-defaults/99-akisen-settings" <<'UCIEOF'
#!/bin/sh
# AkiSenSCWrt v2 first-boot defaults

# ---- 主机名与时钟 ----
uci -q set system.@system[0].hostname='AkiSenSCWrt'
uci -q set system.@system[0].description='AkiSenSCWrt v2 (24.10)'
uci -q set system.@system[0].timezone='CST-8'
uci -q set system.@system[0].zonename='Asia/Shanghai'
uci -q set system.ntp.enabled='1'
uci -q set system.ntp.enable_server='1'
uci -q set system.ntp.server='ntp.aliyun.com' 'time1.cloud.tencent.com' 'cn.pool.ntp.org' 'time.apple.com'

# ---- LAN: 192.168.2.1/24 + IPv6 + 数据包导向 ----
uci -q set network.globals.packet_steering='1'
uci -q set network.lan='interface'
uci -q set network.lan.device='br-lan'
uci -q set network.lan.proto='static'
uci -q set network.lan.ipaddr='192.168.2.1'
uci -q set network.lan.netmask='255.255.255.0'
uci -q set network.lan.ip6assign='60'
uci -q set network.lan.delegate='1'
uci -q set network.lan.ra='server'
uci -q set network.lan.dhcpv6='server'
uci -q set network.lan.ra_slaac='1'
uci -q set network.lan.ra_flags='managed-config' 'other-config'
uci -q set network.lan.dns='192.168.2.1'

# ---- WAN：校园网 DHCP，不拨号 ----
uci -q set network.wan='interface'
uci -q set network.wan.device='eth1'
uci -q set network.wan.proto='dhcp'
uci -q set network.wan.peerdns='1'
uci -q set network.wan6='interface'
uci -q set network.wan6.device='eth1'
uci -q set network.wan6.proto='dhcpv6'
uci -q set network.wan6.reqaddress='try'
uci -q set network.wan6.reqprefix='auto'

# ---- 硬件网络加速：PPE 硬件流卸载 + mt7915e WED + irqbalance ----
uci -q set firewall.@defaults[0].flow_offloading='1'
uci -q set firewall.@defaults[0].flow_offloading_hw='1'

# 通过 /etc/modules.conf 开启开源 mt76 WED 硬件无线加速（不碰 /etc/modules.d 避免 opkg 冲突）
# 注：首次开机写入后，下次重启完全生效
if ! grep -q 'options mt7915e wed_enable=Y' /etc/modules.conf 2>/dev/null; then
    echo 'options mt7915e wed_enable=Y' >> /etc/modules.conf
fi

# 开启 irqbalance（双核自动均衡中断）
if [ -f /etc/config/irqbalance ]; then
    uci -q set irqbalance.irqbalance.enabled='1'
fi

# ---- DHCP 服务：强制下发本机为 DNS 与网关 ----
uci -q set dhcp.lan='dhcp'
uci -q set dhcp.lan.interface='lan'
uci -q set dhcp.lan.start='100'
uci -q set dhcp.lan.limit='200'
uci -q set dhcp.lan.leasetime='12h'
uci -q set dhcp.lan.dhcpv6='server'
uci -q set dhcp.lan.ra='server'
uci -q set dhcp.lan.force='1'
uci -q set dhcp.lan.dns='192.168.2.1'
uci -q set dhcp.@dnsmasq[0].domainneeded='1'
uci -q set dhcp.@dnsmasq[0].localise_queries='1'
uci -q set dhcp.@dnsmasq[0].rebind_protection='0'
uci -q set dhcp.@dnsmasq[0].local='/lan/'
uci -q set dhcp.@dnsmasq[0].domain='lan'

# ---- WiFi：Aris (2.4G) / Aris_5G (5G) — 专治 iPhone 穿两堵墙断连 ----
# 2.4GHz：固定信道 6 + HE20（20MHz 抗校园网拥挤干扰）+ 20dBm
# 5GHz ：固定非 DFS 高功率合法信道 149 + HE80（80MHz 比 160MHz 穿墙 SNR 高 3~6dB，
#        避免 52-64 DFS 被动扫描导致 iPhone 弱信号断连）+ 22dBm + PMF 可选 (ieee80211w=1)
WIFI_24_SSID='Aris'
WIFI_5G_SSID='Aris_5G'
WIFI_KEY="$(cat /etc/akisen-wifi-key 2>/dev/null || true)"
[ "${#WIFI_KEY}" -ge 8 ] || WIFI_KEY='12345678'

if command -v wifi >/dev/null 2>&1; then
    add_wifi() {
        __band="$1"; __ssid="$2"; __htmode="$3"; __chan="$4"; __txpower="$5"; __i="$6"
        uci -q batch <<-EOB
			set wireless.radio${__i}=wifi-device
			set wireless.radio${__i}.type='mac80211'
			set wireless.radio${__i}.path='${__path}'
			set wireless.radio${__i}.channel='${__chan}'
			set wireless.radio${__i}.band='${__band}'
			set wireless.radio${__i}.htmode='${__htmode}'
			set wireless.radio${__i}.country='CN'
			set wireless.radio${__i}.txpower='${__txpower}'
			set wireless.radio${__i}.cell_density='0'
			set wireless.radio${__i}.disabled='0'
			set wireless.default_radio${__i}=wifi-iface
			set wireless.default_radio${__i}.device='radio${__i}'
			set wireless.default_radio${__i}.network='lan'
			set wireless.default_radio${__i}.mode='ap'
			set wireless.default_radio${__i}.ssid='${__ssid}'
			set wireless.default_radio${__i}.encryption='psk2+ccmp'
			set wireless.default_radio${__i}.ieee80211w='1'
			set wireless.default_radio${__i}.ieee80211r='0'
			set wireless.default_radio${__i}.ieee80211k='0'
			set wireless.default_radio${__i}.ieee80211v='0'
			set wireless.default_radio${__i}.key='${WIFI_KEY}'
			set wireless.default_radio${__i}.disabled='0'
		EOB
    }

    rm -f /etc/config/wireless
    touch /etc/config/wireless
    wifi config >/dev/null 2>&1 || true

    IDX=0
    for dev in $(jsonfilter -e '@.radios[*].path' < /etc/board.json 2>/dev/null); do
        __path="${dev}"
        band=$(jsonfilter -e "@.radios[*].band" < /etc/board.json 2>/dev/null | sed -n "$((IDX + 1))p")
        case "${band}" in
            2g) add_wifi '2g' "${WIFI_24_SSID}" 'HE20' '6'   '20' "${IDX}" ;;
            5g) add_wifi '5g' "${WIFI_5G_SSID}" 'HE80' '149' '22' "${IDX}" ;;
            6g) add_wifi '6g' "${WIFI_5G_SSID}" 'HE80' '149' '22' "${IDX}" ;;
            *)  : ;;
        esac
        IDX=$((IDX + 1))
    done

    # 兜底：board.json 没给出 band 时按顺序赋值
    if [ "${IDX}" -eq 0 ]; then
        radio0_path=$(uci -q get wireless.radio0.path)
        radio1_path=$(uci -q get wireless.radio1.path)
        [ -n "${radio0_path}" ] && {
            __path="${radio0_path}"; add_wifi '2g' "${WIFI_24_SSID}" 'HE20' '6' '20' 0; }
        [ -n "${radio1_path}" ] && {
            __path="${radio1_path}"; add_wifi '5g' "${WIFI_5G_SSID}" 'HE80' '149' '22' 1; }
    fi
fi

# ---- 轻量内核态 ksmbd 共享默认配置 ----
mkdir -p /mnt/sda1
if [ -f /etc/config/ksmbd ]; then
    uci -q set ksmbd.@globals[0].workgroup='WORKGROUP'
    uci -q set ksmbd.@globals[0].description='AkiSenSCWrt'
    uci -q set ksmbd.@globals[0].interface='lan'
fi

# ---- 精简版 wechatpush 默认配置：明确关闭流量记录 + 单线程低占用 ----
if [ -f /etc/config/wechatpush ]; then
    uci -q set wechatpush.config.client_usage='0'
    uci -q set wechatpush.config.thread_num='1'
    uci -q set wechatpush.config.sleeptime='60'
    uci -q set wechatpush.config.device_name='AkiSenSCWrt'
    uci -q set wechatpush.config.send_title='AkiSenSCWrt'
fi

# ---- LuCI 默认中文与 Vantage 主题 ----
uci -q set luci.main.lang='zh_cn'
uci -q set luci.main.mediaurlbase='/luci-static/vantage'

# ---- OpenClash 预设（使用预置 Meta 内核，双核 MT7981B 低负载配置，默认关闭等导入订阅） ----
if [ -f /etc/config/openclash ]; then
    uci -q set openclash.config.enable='0'
    uci -q set openclash.config.core_type='Meta'
    uci -q set openclash.config.core_version='linux-arm64'
    uci -q set openclash.config.china_ip_route='1'
    uci -q set openclash.config.geodata_loader='memconservative'
    uci -q set openclash.config.enable_meta_sniffer_pure_ip='0'
    uci -q set openclash.config.enable_tcp_concurrent='0'
    uci -q set openclash.config.router_self_proxy='0'
fi

# ---- 透明代理共存 + TCP BBR sysctl ----
cat > /etc/sysctl.d/99-akisen-proxy.conf <<'SYSCTLEOF'
net.ipv4.ip_forward=1
net.ipv4.conf.all.rp_filter=0
net.ipv4.conf.default.rp_filter=0
net.ipv4.conf.all.route_localnet=1
net.ipv4.tcp_fastopen=3
net.ipv4.tcp_congestion_control=bbr
net.ipv6.conf.all.forwarding=1
net.ipv6.conf.all.accept_ra=2
net.ipv6.conf.default.accept_ra=2
SYSCTLEOF

uci -q commit system
uci -q commit network
uci -q commit firewall
uci -q commit dhcp
uci -q commit wireless 2>/dev/null || true
uci -q commit ksmbd 2>/dev/null || true
uci -q commit wechatpush 2>/dev/null || true
uci -q commit irqbalance 2>/dev/null || true
uci -q commit luci 2>/dev/null || true
uci -q commit openclash 2>/dev/null || true

rm -f /etc/akisen-wifi-key
exit 0
UCIEOF

chmod 0755 "${OVERLAY}/etc/uci-defaults/99-akisen-settings"

echo "======================================================"
echo " DIY part2 完成"
echo "  第三方包目录:"
for d in luci-app-openclash luci-app-easytier luci-theme-vantage; do
    if [ -d "${OPENWRT_DIR}/package/${d}" ]; then
        echo "    [有] package/${d}"
    else
        echo "    [无] package/${d}   <-- 若由官方 feed 提供可忽略"
    fi
done
if [ -x "${OVERLAY}/etc/openclash/core/clash_meta" ]; then
    echo "    [有] ${OVERLAY}/etc/openclash/core/clash_meta"
else
    echo "    [无] clash_meta（未成功下载预置内核）"
fi
echo "  overlay: ${OVERLAY}"
echo "======================================================"
