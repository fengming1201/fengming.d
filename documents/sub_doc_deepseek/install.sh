#!/bin/bash
#
# 安装 DSH Web UI 的用户级 systemd 服务
#   1. 停止正在运行的 dsh-web 服务
#   2. 删除旧的 wrapper / service 文件（含历史备份）
#   3. 从头安装 dsh-web-wrapper.sh 与 dsh-web.service
#   4. 启用并启动 dsh-web 服务
#
# 每次执行都会完整走一遍“停止 -> 清理 -> 安装 -> 启动”流程，
# 保证安装结果与当前脚本目录中的文件一致。
#
# 用法: ./install.sh
#

set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

WRAPPER_SRC="${SCRIPT_DIR}/dsh-web-wrapper.sh"
SERVICE_SRC="${SCRIPT_DIR}/dsh-web.service"

WRAPPER_DST="${HOME}/.local/bin/dsh-web-wrapper.sh"
SERVICE_DST="${HOME}/.config/systemd/user/dsh-web.service"

SERVICE_NAME="dsh-web.service"
LISTEN_PORT="3080"

info()  { echo "[INFO]  $*"; }
warn()  { echo "[WARN]  $*" >&2; }
error() { echo "[ERROR] $*" >&2; }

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

check_systemd_user()
{
	if ! systemctl --user show-environment >/dev/null 2>&1;then
		error "systemctl --user 不可用，无法管理用户级服务。"
		error "请确认当前是正常登录会话，且 XDG_RUNTIME_DIR 已设置。"
		exit 1
	fi
}

stop_service()
{
	if systemctl --user is-active --quiet "${SERVICE_NAME}";then
		info "停止正在运行的 ${SERVICE_NAME} ..."
		systemctl --user stop "${SERVICE_NAME}"
		info "服务已停止"
	else
		info "${SERVICE_NAME} 未在运行，无需停止"
	fi
}

remove_old_files()
{
	local file
	for file in "${WRAPPER_DST}" "${SERVICE_DST}";do
		if [ -e "${file}" ];then
			info "删除旧文件: ${file}"
			rm -f -- "${file}"
		fi
	done

	local baks=()
	shopt -s nullglob
	baks=( "${WRAPPER_DST}".bak.* "${SERVICE_DST}".bak.* )
	shopt -u nullglob
	if [ ${#baks[@]} -gt 0 ];then
		info "清理旧备份文件:"
		printf '  %s\n' "${baks[@]}"
		rm -f -- "${baks[@]}"
	fi
}

install_wrapper()
{
	if [ ! -f "${WRAPPER_SRC}" ];then
		error "缺少 wrapper 源文件: ${WRAPPER_SRC}"
		exit 1
	fi

	install -D -m 0755 "${WRAPPER_SRC}" "${WRAPPER_DST}"
	info "已安装 wrapper: ${WRAPPER_DST}"
}

install_service()
{
	if [ ! -f "${SERVICE_SRC}" ];then
		error "缺少 service 源文件: ${SERVICE_SRC}"
		exit 1
	fi

	local tmp
	tmp="$(mktemp)"
	# 将模板中的 /home/lshm 替换为当前用户 HOME，便于其他用户复用
	sed "s#/home/lshm#${HOME}#g" "${SERVICE_SRC}" > "${tmp}"
	install -D -m 0644 "${tmp}" "${SERVICE_DST}"
	rm -f "${tmp}"
	info "已安装 service: ${SERVICE_DST}"
}

start_service()
{
	info "重新加载 systemd 用户配置..."
	systemctl --user daemon-reload

	info "启用并启动 ${SERVICE_NAME} ..."
	systemctl --user enable "${SERVICE_NAME}" >/dev/null
	systemctl --user start "${SERVICE_NAME}"

	for _ in {1..10};do
		if systemctl --user is-active --quiet "${SERVICE_NAME}";then
			break
		fi
		sleep 1
	done

	if ! systemctl --user is-active --quiet "${SERVICE_NAME}";then
		error "${SERVICE_NAME} 启动失败，最近日志如下:"
		journalctl --user -u "${SERVICE_NAME}" -n 20 --no-pager >&2 || true
		exit 1
	fi

	info "服务已启动:"
	systemctl --user status "${SERVICE_NAME}" --no-pager -l | sed -n '1,8p' || true
}

check_listen()
{
	if ! command -v ss >/dev/null 2>&1;then
		return 0
	fi

	local listen=""
	local _
	# dsh 启动需要数秒，最多等待 20 秒
	for _ in {1..20};do
		listen="$(ss -lnt 2>/dev/null | awk -v p=":${LISTEN_PORT}" '$4 ~ p {print $4; exit}')"
		if [ -n "${listen}" ];then
			break
		fi
		sleep 1
	done

	if [ -z "${listen}" ];then
		warn "未检测到 ${LISTEN_PORT} 端口监听，请检查日志。"
		return 0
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

check_linger()
{
	local linger
	linger="$(loginctl show-user "$(id -un)" -p Linger --value 2>/dev/null || true)"
	if [ "${linger}" != "yes" ];then
		warn "未开启 linger：SSH 会话退出后服务可能停止。"
		warn "如需常驻，请执行: sudo loginctl enable-linger $(id -un)"
	fi
}

main()
{
	info "开始重新安装 DSH Web UI 用户级服务"
	info "脚本目录: ${SCRIPT_DIR}"

	check_dsh
	check_systemd_user

	stop_service
	remove_old_files

	install_wrapper
	install_service

	start_service
	check_listen
	check_linger

	cat <<EOF

安装完成。
  服务名   : ${SERVICE_NAME}
  wrapper  : ${WRAPPER_DST}
  配置文件 : ${SERVICE_DST}

常用命令:
  systemctl --user status ${SERVICE_NAME}
  systemctl --user restart ${SERVICE_NAME}
  journalctl --user -u ${SERVICE_NAME} -f

本机访问:
  http://127.0.0.1:${LISTEN_PORT}

远程访问（在 Windows/本机执行 SSH 端口转发）:
  ssh -N -L ${LISTEN_PORT}:127.0.0.1:${LISTEN_PORT} <VM_USER>@<VM_IP>
EOF
}

main "$@"
