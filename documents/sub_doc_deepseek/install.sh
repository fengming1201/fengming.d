#!/bin/bash
#
# 管理 DSH Web UI 的用户级 systemd 服务
#
# 命令:
#   help       打印帮助信息（不带参数时默认执行）
#   install    停止旧服务、清理旧文件并从头安装
#   uninstall  停止并禁用服务，删除已安装的文件
#   status     查看服务状态
#   restart    重启服务
#
# install 会完整走一遍“检查 -> 停止 -> 清理 -> 安装 -> 启动”流程：
#   1. 检查运行环境、依赖命令与源文件
#   2. 确认 systemctl --user 可用，并开启 linger
#   3. 停止正在运行的 dsh-web 服务，等待其完全退出
#   4. 删除旧的 wrapper / service / cordis.patch.yml 文件（含历史备份）
#   5. 从头安装 dsh-web-wrapper.sh、dsh-web.service 与 cordis.patch.yml
#   6. 启用并启动服务，等待服务 active 且端口开始监听
#
# 可通过环境变量调整等待时间（秒）:
#   WAIT_STOP_TIMEOUT   等待服务停止，默认 20
#   WAIT_ACTIVE_TIMEOUT 等待服务 active，默认 30
#   WAIT_PORT_TIMEOUT   等待端口监听，默认 30
#
# 用法: ./install.sh <help|install|uninstall|status|restart>
#

set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

WRAPPER_SRC="${SCRIPT_DIR}/dsh-web-wrapper.sh"
SERVICE_SRC="${SCRIPT_DIR}/dsh-web.service"
CORDIS_SRC="${SCRIPT_DIR}/cordis.patch.yml"

WRAPPER_DST="${HOME}/.local/bin/dsh-web-wrapper.sh"
SERVICE_DST="${HOME}/.config/systemd/user/dsh-web.service"
CORDIS_DST="${HOME}/.dsh/profiles/web/cordis.patch.yml"

SERVICE_NAME="dsh-web.service"
LISTEN_PORT="3080"

WAIT_STOP_TIMEOUT="${WAIT_STOP_TIMEOUT:-20}"
WAIT_ACTIVE_TIMEOUT="${WAIT_ACTIVE_TIMEOUT:-30}"
WAIT_PORT_TIMEOUT="${WAIT_PORT_TIMEOUT:-30}"

info()  { echo "[INFO]  $*"; }
warn()  { echo "[WARN]  $*" >&2; }
error() { echo "[ERROR] $*" >&2; }

require_commands()
{
	local cmd
	local missing=0

	for cmd in systemctl loginctl journalctl sleep id;do
		if ! command -v "${cmd}" >/dev/null 2>&1;then
			error "缺少必要命令: ${cmd}"
			missing=1
		fi
	done

	if [ "${missing}" -ne 0 ];then
		exit 1
	fi

	if ! command -v ss >/dev/null 2>&1;then
		warn "未找到 ss 命令（iproute2），将跳过端口监听检查。"
	fi
}

require_install_commands()
{
	local cmd
	local missing=0

	for cmd in install mktemp sed awk grep;do
		if ! command -v "${cmd}" >/dev/null 2>&1;then
			error "安装所需命令缺失: ${cmd}"
			missing=1
		fi
	done

	if [ "${missing}" -ne 0 ];then
		exit 1
	fi
}

validate_timeouts()
{
	local name
	local value

	for name in WAIT_STOP_TIMEOUT WAIT_ACTIVE_TIMEOUT WAIT_PORT_TIMEOUT;do
		value="${!name}"
		case "${value}" in
			''|*[!0-9]*)
				error "${name} 必须是非负整数，当前值: ${value}"
				exit 1
				;;
		esac
	done
}

check_home()
{
	if [ -z "${HOME:-}" ];then
		error "环境变量 HOME 未设置。"
		exit 1
	fi

	if [ ! -d "${HOME}" ];then
		error "HOME 目录不存在: ${HOME}"
		exit 1
	fi
}

check_source_files()
{
	local file

	for file in "${WRAPPER_SRC}" "${SERVICE_SRC}" "${CORDIS_SRC}";do
		if [ ! -f "${file}" ];then
			error "缺少源文件: ${file}"
			exit 1
		fi
		if [ ! -r "${file}" ];then
			error "源文件不可读: ${file}"
			exit 1
		fi
	done

	if ! grep -q '^ExecStart=' "${SERVICE_SRC}";then
		error "service 模板格式异常，缺少 ExecStart: ${SERVICE_SRC}"
		exit 1
	fi
}

check_dsh()
{
	if command -v dsh >/dev/null 2>&1; then
		info "已找到 dsh: $(command -v dsh)"
		return 0
	fi

	if [ -s "${HOME}/.nvm/nvm.sh" ]; then
		local dsh_path
		dsh_path="$(bash -c 'export NVM_DIR="$HOME/.nvm"; . "$NVM_DIR/nvm.sh" >/dev/null 2>&1; command -v dsh' 2>/dev/null || true)"
		if [ -n "${dsh_path}" ]; then
			info "已通过 nvm 找到 dsh: ${dsh_path}"
			return 0
		fi
	fi

	error "未找到 dsh 命令，请先安装:"
	error "  npm install -g @deepseek-ai/dsh"
	exit 1
}

check_linger_state()
{
	local user=$1
	loginctl show-user "${user}" -p Linger --value 2>/dev/null || true
}

enable_linger()
{
	local user
	user="$(id -un)"

	local linger
	linger="$(check_linger_state "${user}")"
	if [ "${linger}" = "yes" ];then
		info "linger 已开启，未登录时服务也可运行（用户: ${user}）"
		return 0
	fi

	info "开启 linger（用户: ${user}），使服务在未登录时也能运行..."
	if ! loginctl enable-linger "${user}" 2>/dev/null;then
		if command -v sudo >/dev/null 2>&1 && sudo -n true 2>/dev/null;then
			info "使用 sudo 开启 linger..."
			sudo -n loginctl enable-linger "${user}" 2>/dev/null || true
		elif [ -t 0 ];then
			info "需要管理员权限，可能会提示输入 sudo 密码..."
			sudo loginctl enable-linger "${user}" || true
		else
			warn "当前无 sudo 免密权限且非交互环境，无法自动开启 linger。"
		fi
	fi

	local i
	for ((i=0; i<5; i++));do
		linger="$(check_linger_state "${user}")"
		if [ "${linger}" = "yes" ];then
			info "linger 已开启"
			return 0
		fi
		sleep 1
	done

	warn "linger 开启失败，SSH 会话退出后服务可能停止。"
	warn "请手动执行: sudo loginctl enable-linger ${user}"
	return 0
}

check_systemd_user()
{
	local user
	user="$(id -un)"

	if [ -z "${XDG_RUNTIME_DIR:-}" ];then
		warn "XDG_RUNTIME_DIR 未设置，systemd 用户实例可能不可用。"
	elif [ ! -d "${XDG_RUNTIME_DIR}" ];then
		warn "XDG_RUNTIME_DIR 目录不存在: ${XDG_RUNTIME_DIR}"
	fi

	local i
	for ((i=0; i<5; i++));do
		if systemctl --user show-environment >/dev/null 2>&1;then
			info "systemctl --user 工作正常"
			return 0
		fi
		sleep 1
	done

	# 用户实例未就绪时，尝试开启 linger 后再检查一次
	warn "systemctl --user 暂不可用，尝试开启 linger 后重试..."
	enable_linger

	for ((i=0; i<10; i++));do
		if systemctl --user show-environment >/dev/null 2>&1;then
			info "systemctl --user 工作正常"
			return 0
		fi
		sleep 1
	done

	error "无法连接 systemd 用户实例（systemctl --user 不可用）。"
	error "排查建议:"
	error "  1) 确认当前是正常登录会话，而非无 systemd 的容器环境"
	error "  2) 检查 XDG_RUNTIME_DIR: ${XDG_RUNTIME_DIR:-<未设置>}"
	error "  3) 确认 linger: loginctl show-user ${user} | grep Linger"
	error "  4) 尝试开启 linger: sudo loginctl enable-linger ${user}"
	exit 1
}

wait_service_stopped()
{
	local timeout=$1
	local i

	for ((i=0; i<timeout; i++));do
		if ! systemctl --user is-active --quiet "${SERVICE_NAME}";then
			return 0
		fi
		sleep 1
	done
	return 1
}

wait_service_active()
{
	local timeout=$1
	local i

	for ((i=0; i<timeout; i++));do
		if systemctl --user is-active --quiet "${SERVICE_NAME}";then
			return 0
		fi
		sleep 1
	done
	return 1
}

stop_service()
{
	if ! systemctl --user is-active --quiet "${SERVICE_NAME}";then
		info "${SERVICE_NAME} 未在运行，无需停止"
		return 0
	fi

	info "停止正在运行的 ${SERVICE_NAME}，最多等待 ${WAIT_STOP_TIMEOUT} 秒..."
	systemctl --user stop "${SERVICE_NAME}"

	if ! wait_service_stopped "${WAIT_STOP_TIMEOUT}";then
		error "等待服务停止超时，为避免删除运行中的文件，安装中止。"
		systemctl --user status "${SERVICE_NAME}" --no-pager -l | sed -n '1,10p' >&2 || true
		exit 1
	fi

	info "服务已停止"
}

remove_old_files()
{
	local file
	for file in "${WRAPPER_DST}" "${SERVICE_DST}" "${CORDIS_DST}";do
		if [ -e "${file}" ];then
			info "删除旧文件: ${file}"
			rm -f -- "${file}"
		fi
	done

	local baks=()
	shopt -s nullglob
	baks=( "${WRAPPER_DST}".bak.* "${SERVICE_DST}".bak.* "${CORDIS_DST}".bak.* )
	shopt -u nullglob
	if [ ${#baks[@]} -gt 0 ];then
		info "清理旧备份文件:"
		printf '  %s\n' "${baks[@]}"
		rm -f -- "${baks[@]}"
	fi
}

install_wrapper()
{
	install -D -m 0755 "${WRAPPER_SRC}" "${WRAPPER_DST}"
	info "已安装 wrapper: ${WRAPPER_DST}"
}

install_service()
{
	local tmp
	tmp="$(mktemp)"
	# 将模板中的 /home/lshm 替换为当前用户 HOME，便于其他用户复用
	sed "s#/home/lshm#${HOME}#g" "${SERVICE_SRC}" > "${tmp}"
	install -D -m 0644 "${tmp}" "${SERVICE_DST}"
	rm -f "${tmp}"
	info "已安装 service: ${SERVICE_DST}"
}

install_cordis()
{
	install -D -m 0644 "${CORDIS_SRC}" "${CORDIS_DST}"
	info "已安装 cordis 配置: ${CORDIS_DST}"
}

get_listen_addr()
{
	ss -lnt 2>/dev/null | awk -v port="${LISTEN_PORT}" '
		{
			n = split($4, a, ":")
			if (n > 0 && a[n] == port) {
				print $4
				exit
			}
		}
	'
}

check_port_free()
{
	if ! command -v ss >/dev/null 2>&1;then
		return 0
	fi

	local listen
	listen="$(get_listen_addr)"
	if [ -n "${listen}" ];then
		warn "端口 ${LISTEN_PORT} 已被占用: ${listen}"
		warn "占用详情:"
		ss -lntp 2>/dev/null | awk -v port="${LISTEN_PORT}" '
			{
				n = split($4, a, ":")
				if (n > 0 && a[n] == port) {
					print "  " $0
				}
			}
		' >&2 || true
		warn "如非本服务进程，请先释放端口，否则启动可能失败。"
	fi
}

start_service()
{
	info "重新加载 systemd 用户配置..."
	systemctl --user daemon-reload

	info "启用 ${SERVICE_NAME} ..."
	systemctl --user enable "${SERVICE_NAME}" >/dev/null
	if ! systemctl --user is-enabled --quiet "${SERVICE_NAME}";then
		error "启用服务失败: ${SERVICE_NAME}"
		exit 1
	fi

	info "启动 ${SERVICE_NAME}，最多等待 ${WAIT_ACTIVE_TIMEOUT} 秒..."
	systemctl --user start "${SERVICE_NAME}"

	if ! wait_service_active "${WAIT_ACTIVE_TIMEOUT}";then
		error "等待服务变为 active 超时（${WAIT_ACTIVE_TIMEOUT} 秒），最近日志如下:"
		journalctl --user -u "${SERVICE_NAME}" -n 30 --no-pager >&2 || true
		exit 1
	fi

	info "服务已进入 active 状态:"
	systemctl --user status "${SERVICE_NAME}" --no-pager -l | sed -n '1,8p' || true
}

check_listen()
{
	if ! command -v ss >/dev/null 2>&1;then
		warn "未找到 ss 命令，跳过端口监听检查。"
		return 0
	fi

	info "等待 ${LISTEN_PORT} 端口监听，最多 ${WAIT_PORT_TIMEOUT} 秒..."
	local listen=""
	local i

	for ((i=0; i<WAIT_PORT_TIMEOUT; i++));do
		listen="$(get_listen_addr)"
		if [ -n "${listen}" ];then
			break
		fi
		sleep 1
	done

	if [ -z "${listen}" ];then
		error "等待 ${LISTEN_PORT} 端口监听超时（${WAIT_PORT_TIMEOUT} 秒），最近日志如下:"
		journalctl --user -u "${SERVICE_NAME}" -n 30 --no-pager >&2 || true
		exit 1
	fi

	info "监听地址: ${listen}"
	case "${listen}" in
		127.0.0.1:*|\[::1\]:*)
			;;
		*)
			warn "服务监听了非回环地址 (${listen})，请注意安全风险。"
			;;
	esac
}

get_primary_ip()
{
	local ip=""

	if command -v ip >/dev/null 2>&1;then
		ip="$(ip -4 route get 1.1.1.1 2>/dev/null | awk '
			{
				for (i=1; i<=NF; i++) {
					if ($i == "src") {
						print $(i+1)
						exit
					}
				}
			}
		')"
	fi

	if [ -z "${ip}" ] && command -v hostname >/dev/null 2>&1;then
		ip="$(hostname -I 2>/dev/null | awk '
			{
				for (i=1; i<=NF; i++) {
					if ($i ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ && $i !~ /^127\./) {
						print $i
						exit
					}
				}
			}
		')"
	fi

	echo "${ip}"
}

usage()
{
	cat <<EOF
用法: ${0##*/} <命令>

命令:
  help       打印本帮助信息（不带参数时默认执行）
  install    停止旧服务、清理旧文件并从头安装
  uninstall  停止并禁用服务，删除已安装的文件
  status     列出服务状态（等价于 systemctl --user status --now ${SERVICE_NAME}）
  restart    重启服务（等价于 systemctl --user restart --now ${SERVICE_NAME}）

install 可用环境变量:
  WAIT_STOP_TIMEOUT    等待服务停止，默认 ${WAIT_STOP_TIMEOUT} 秒
  WAIT_ACTIVE_TIMEOUT  等待服务 active，默认 ${WAIT_ACTIVE_TIMEOUT} 秒
  WAIT_PORT_TIMEOUT    等待端口监听，默认 ${WAIT_PORT_TIMEOUT} 秒
EOF
}

do_install()
{
	info "开始重新安装 DSH Web UI 用户级服务"
	info "脚本目录: ${SCRIPT_DIR}"

	require_commands
	require_install_commands
	validate_timeouts
	check_home
	check_source_files
	check_dsh

	check_systemd_user
	enable_linger

	stop_service
	remove_old_files

	install_wrapper
	install_service
	install_cordis

	check_port_free
	start_service
	check_listen

	local current_user
	local current_ip
	current_user="$(id -un)"
	current_ip="$(get_primary_ip)"

	cat <<EOF

安装完成。
  服务名   : ${SERVICE_NAME}
  wrapper  : ${WRAPPER_DST}
  service  : ${SERVICE_DST}
  cordis   : ${CORDIS_DST}

常用命令:
  ${0##*/} status
  ${0##*/} restart
  journalctl --user -u ${SERVICE_NAME} -f

本机访问:
  http://127.0.0.1:${LISTEN_PORT}

远程访问（在 Windows/本机执行 SSH 端口转发）:
  ssh -N -L ${LISTEN_PORT}:127.0.0.1:${LISTEN_PORT} ${current_user}@${current_ip:-<VM_IP>}
EOF
}

do_uninstall()
{
	info "开始卸载 DSH Web UI 用户级服务"

	require_commands
	check_home
	check_systemd_user

	stop_service

	if systemctl --user is-enabled --quiet "${SERVICE_NAME}" 2>/dev/null;then
		info "禁用 ${SERVICE_NAME} ..."
		if ! systemctl --user disable "${SERVICE_NAME}" >/dev/null 2>&1;then
			warn "禁用服务失败，继续清理文件。"
		fi
	else
		info "${SERVICE_NAME} 未启用，无需禁用"
	fi

	remove_old_files

	info "重新加载 systemd 用户配置..."
	systemctl --user daemon-reload

	info "卸载完成。"
}

do_status()
{
	require_commands
	check_systemd_user
	systemctl --user status --now "${SERVICE_NAME}"
}

do_restart()
{
	require_commands
	check_systemd_user

	info "重启 ${SERVICE_NAME} ..."
	systemctl --user restart --now "${SERVICE_NAME}"
	info "重启完成"
}

main()
{
	local command="${1:-help}"

	case "${command}" in
		help|-h|--help)
			usage
			;;
		install)
			do_install
			;;
		uninstall)
			do_uninstall
			;;
		status)
			do_status
			;;
		restart)
			do_restart
			;;
		*)
			error "未知命令: ${command}"
			echo >&2
			usage >&2
			exit 2
			;;
	esac
}

main "$@"
