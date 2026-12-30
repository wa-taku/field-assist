#!/usr/bin/env bash
# 片方のブラウザだけの回線を切れるように、別の回線を1本作る。管理者の権限で動かす
# 使い方: net.sh setup|cut|heal|cut-calls|heal-calls|remove（calls は、通話の接続だけ）
set -euo pipefail
phone="ip netns exec phone"

# 届いたものも、送るものも、黙って捨てる。電波が切れたときと同じく、相手からは返事が来ないだけに見える
wire() {
  iptables -t raw "$1" PREROUTING -i vhost -j DROP
  iptables -t mangle "$1" POSTROUTING -o vhost -j DROP
}

# 通話の接続だけを止める。サーバーのAPIには届く
calls() {
  iptables -t raw "$1" PREROUTING -i vhost -p tcp --dport 7880 -j DROP
  iptables -t raw "$1" PREROUTING -i vhost -p udp -j DROP
}

case $1 in
setup)
  ip netns add phone
  ip link add vhost type veth peer name vphone netns phone
  ip address add 10.77.0.1/24 dev vhost
  ip link set vhost up
  $phone ip address add 10.77.0.2/24 dev vphone
  $phone ip link set vphone up
  $phone ip link set lo up
  $phone ip route add default via 10.77.0.1
  # この回線の中でも、このPC自身（127.0.0.1）でサーバーにつながるようにする
  $phone sysctl -qw net.ipv4.conf.all.route_localnet=1
  for port in 8080 8000 7880; do
    $phone iptables -t nat -A OUTPUT -p tcp -d 127.0.0.1 --dport $port -j DNAT --to-destination 10.77.0.1:$port
  done
  $phone iptables -t nat -A POSTROUTING -o vphone -j SNAT --to-source 10.77.0.2
  ;;
cut) wire -I ;;
heal) wire -D ;;
cut-calls) calls -I ;;
heal-calls) calls -D ;;
remove) ip netns delete phone ;;
esac
