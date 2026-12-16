#!/usr/bin/env bash

handle_error() {
    local line=$1
    local exit_code=$?
    echo "An error occurred on line $line with exit status $exit_code"
    exit $exit_code
}

trap 'handle_error $LINENO' ERR
set -e

server_host="${ERPGENEX_SERVER_HOST:-$(hostname -f 2>/dev/null || hostname -I | awk '{print $1}')}"

normalize_site_name() {
    local raw="$1"
    raw=$(echo "$raw" | tr '[:upper:]' '[:lower:]')
    raw=$(echo "$raw" | sed -E 's#^[a-z]+://##; s#/.*$##; s/:[0-9]+$//; s/[^a-z0-9.-]+/-/g; s/-+/-/g; s/^-//; s/-$//')
    if [[ -z "$raw" ]]; then
        raw="site-$(date +%s)"
    fi
    echo "$raw"
}

is_ip_address() {
    [[ "$1" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]
}

YELLOW='\033[1;33m'
GREEN='\033[0;32m'
RED='\033[0;31m'
LIGHT_BLUE='\033[1;34m'
NC='\033[0m' 

SUPPORTED_DISTRIBUTIONS=("Ubuntu" "Debian")
SUPPORTED_VERSIONS=("24.04" "23.04" "22.04" "20.04" "12" "11" "10" "9" "8")

check_os() {
    local os_name=$(lsb_release -is)
    local os_version=$(lsb_release -rs)
    local os_supported=false
    local version_supported=false

    for i in "${SUPPORTED_DISTRIBUTIONS[@]}"; do
        if [[ "$i" = "$os_name" ]]; then
            os_supported=true
            break
        fi
    done

    for i in "${SUPPORTED_VERSIONS[@]}"; do
        if [[ "$i" = "$os_version" ]]; then
            version_supported=true
            break
        fi
    done

    if [[ "$os_supported" = false ]] || [[ "$version_supported" = false ]]; then
        echo -e "${RED}This script is not compatible with your operating system or its version.${NC}"
        exit 1
    fi
}

check_os

os_version=$(lsb_release -rs)
os_name=$(lsb_release -is)

OS="$(uname)"
case $OS in
  'Linux')
    OS='Linux'
    if [ -f /etc/redhat-release ] ; then
      DISTRO='CentOS'
    elif [ -f /etc/debian_version ] ; then
      if [ "$(lsb_release -si)" == "Ubuntu" ]; then
        DISTRO='Ubuntu'
      else
        DISTRO='Debian'
      fi
    fi
    ;;
  *) ;;
esac

ask_twice() {
    local prompt="$1"
    local secret="$2"
    local val1 val2

    while true; do
        if [ "$secret" = "true" ]; then
            read -rsp "$prompt: " val1
            echo >&2
        else
            read -rp "$prompt: " val1
            echo >&2
        fi

        if [ "$secret" = "true" ]; then
            read -rsp "Confirm password: " val2
            echo >&2
        else
            read -rp "Confirm: " val2
            echo >&2
        fi

        if [ "$val1" = "$val2" ]; then
            if [ "$secret" = "true" ]; then
                printf "${GREEN}Password confirmed${NC}\n" >&2
            else
                printf "${GREEN}Confirmed${NC}\n" >&2
            fi
            echo "$val1"
            break
        else
            printf "${RED}Inputs do not match. Please try again${NC}\n" >&2
            echo -e "\n"
        fi
    done
}

extract_app_name_from_setup() {
    local setup_file="$1"
    local app_name=""
    
    if [[ -f "$setup_file" ]]; then
        app_name=$(grep -oE 'name\s*=\s*["\047][^"\047]+["\047]' "$setup_file" 2>/dev/null | head -1 | sed -E 's/.*name\s*=\s*["\047]([^"\047]+)["\047].*/\1/')
        
        if [[ -z "$app_name" ]]; then
            app_name=$(grep -oE 'name\s*=\s*["\047][^"\047]*["\047]' "$setup_file" 2>/dev/null | head -1 | sed -E 's/.*["\047]([^"\047]+)["\047].*/\1/')
        fi
        
        if [[ -z "$app_name" ]]; then
            app_name=$(awk '/setup\s*\(/,/\)/ { if (/name\s*=/) { gsub(/.*name\s*=\s*["\047]/, ""); gsub(/["\047].*/, ""); print; exit } }' "$setup_file" 2>/dev/null | head -1 | tr -d ' \t')
        fi
        
        if [[ -z "$app_name" ]]; then
            app_name=$(grep "name.*=" "$setup_file" 2>/dev/null | head -1 | sed -E 's/.*["\047]([^"\047]+)["\047].*/\1/' | tr -d ' \t')
        fi
        
        if [[ -z "$app_name" ]]; then
            local app_base_dir=$(dirname "$setup_file")
            for subdir in "$app_base_dir"/*/; do
                if [[ -d "$subdir" && -f "$subdir/__init__.py" ]]; then
                    local module_dir=$(basename "$subdir")
                    if [[ -n "$module_dir" && "$module_dir" != "." && "$module_dir" != "tests" && "$module_dir" != "docs" ]]; then
                        app_name="$module_dir"
                        break
                    fi
                fi
            done
        fi
    fi
    
    echo "$app_name"
}

check_existing_installations() {
    local existing_installations=()
    local installation_paths=()
    
    local search_paths=(
        "$HOME/$bench_name"
        "/home/*/$bench_name"
        "/opt/$bench_name"
        "/var/www/$bench_name"
    )
    
    echo -e "${YELLOW}Checking for existing Frappe bench installations...${NC}"
    
    for path in "${search_paths[@]}"; do
        if [[ -d "$path" ]] && [[ -f "$path/apps/frappe/frappe/__init__.py" ]]; then
            local version_info=""
            if [[ -f "$path/apps/frappe/frappe/__version__.py" ]]; then
                version_info=$(grep -o 'version.*=.*[0-9]' "$path/apps/frappe/frappe/__version__.py" 2>/dev/null || echo "unknown")
            fi
            
            local branch_info=""
            if [[ -d "$path/apps/frappe/.git" ]]; then
                branch_info=$(cd "$path/apps/frappe" && git branch --show-current 2>/dev/null || echo "unknown")
            fi
            
            existing_installations+=("$path")
            installation_paths+=("Path: $path | Version: $version_info | Branch: $branch_info")
        fi
    done
    
    if [[ ${#existing_installations[@]} -gt 0 ]]; then
        echo ""
        echo -e "${RED}⚠️  EXISTING FRAPPE BENCH INSTALLATION(S) DETECTED ⚠️${NC}"
        echo ""
        echo -e "${YELLOW}Found the following bench installation(s):${NC}"
        for info in "${installation_paths[@]}"; do
            echo -e "${LIGHT_BLUE}• $info${NC}"
        done
        echo ""
        echo -e "${RED}WARNING: Installing different Frappe bench versions on the same server can cause:${NC}"
        echo -e "${YELLOW}• Port conflicts (Redis, Node.js services)${NC}"
        echo -e "${YELLOW}• Dependency version conflicts${NC}"
        echo -e "${YELLOW}• Supervisor configuration conflicts${NC}"
        echo -e "${YELLOW}• Database schema incompatibilities${NC}"
        echo -e "${YELLOW}• System instability${NC}"
        echo ""
        echo -e "${LIGHT_BLUE}Recommended actions:${NC}"
        echo -e "${GREEN}1. Use the existing installation if it meets your needs${NC}"
        echo -e "${GREEN}2. Backup and remove existing installation before installing new version${NC}"
        echo -e "${GREEN}3. Use a fresh server/container for the new installation${NC}"
        echo -e "${GREEN}4. Use different users/paths if you must have multiple versions${NC}"
        echo ""
        
        read -p "Do you want to continue anyway? (yes/no): " conflict_confirm
        conflict_confirm=$(echo "$conflict_confirm" | tr '[:upper:]' '[:lower:]')
        
        if [[ "$conflict_confirm" != "yes" && "$conflict_confirm" != "y" ]]; then
            echo -e "${GREEN}Installation cancelled. Good choice for system stability!${NC}"
            exit 0
        else
            echo -e "${YELLOW}Proceeding with installation despite existing installations...${NC}"
            echo -e "${RED}You've been warned about potential conflicts!${NC}"
        fi
    else
        echo -e "${GREEN}✓ No existing bench installations found.${NC}"
    fi
}

detect_best_branch() {
    local repo_url="$1"
    local preferred_version="$2"
    local repo_name="$3"
    
    echo -e "${LIGHT_BLUE}🔍 Detecting available branches for $repo_name...${NC}" >&2
    
    local branches=$(git ls-remote --heads "$repo_url" 2>/dev/null | awk '{print $2}' | sed 's|refs/heads/||' | sort -V)
    
    if [[ -z "$branches" ]]; then
        echo -e "${RED}⚠ Could not fetch branches from $repo_url${NC}" >&2
        echo ""
        return 1
    fi
    
    local branch_priorities=()
    
    case "$repo_name" in
        "crm"|"helpdesk"|"builder"|"drive"|"gameplan")
            echo -e "${YELLOW}🎯 Using 'main' branch for Frappe $repo_name (recommended)${NC}" >&2
            if echo "$branches" | grep -q "^main$"; then
                echo -e "${GREEN}✅ Selected branch: main${NC}" >&2
                echo "main"
                return 0
            elif echo "$branches" | grep -q "^master$"; then
                echo -e "${YELLOW}⚠ 'main' not found, falling back to 'master'${NC}" >&2
                echo "master"
                return 0
            fi
            ;;
        "hrms"|"lms")
            echo -e "${YELLOW}🎯 Detecting best branch for Frappe $repo_name...${NC}" >&2
            ;;
    esac
    
    case "$preferred_version" in
        "version-16")
            branch_priorities=("version-16" "version-15" "develop" "main" "master" "version-14" "version-13")
            ;;
        "version-15"|"develop")
            branch_priorities=("version-15" "develop" "main" "master" "version-14" "version-13")
            ;;
        "version-14")
            branch_priorities=("version-14" "main" "master" "develop" "version-15" "version-13")
            ;;
        "version-13")
            branch_priorities=("version-13" "main" "master" "version-14" "develop" "version-15")
            ;;
        *)
            branch_priorities=("main" "master" "develop")
            ;;
    esac
    
    for priority_branch in "${branch_priorities[@]}"; do
        if echo "$branches" | grep -q "^$priority_branch$"; then
            echo -e "${GREEN}✅ Selected branch: $priority_branch${NC}" >&2
            echo "$priority_branch"
            return 0
        fi
    done
    
    local fallback_branch=$(echo "$branches" | head -1)
    echo -e "${YELLOW}⚠ Using fallback branch: $fallback_branch${NC}" >&2
    echo "$fallback_branch"
    return 0
}

echo -e "${LIGHT_BLUE}Welcome to the ErpGenex installer...${NC}"
echo -e "\n"
sleep 3

echo -e "${YELLOW}Choose the Frappe bench branch / version to install:${NC}"

versions=("Version 13" "Version 14" "Version 15" "Version 16" "Develop")
select version_choice in "${versions[@]}"; do
    case $REPLY in
        1) bench_version="version-13"; break;;
        2) bench_version="version-14"; break;;
        3) bench_version="version-15"; break;;
        4) bench_version="version-16"; break;;
        5) bench_version="develop"; 
           echo ""
           echo -e "${RED}⚠️  WARNING: DEVELOP VERSION ⚠️${NC}"
           echo ""
           echo -e "${YELLOW}The develop branch contains bleeding-edge code that:${NC}"
           echo -e "${RED}• Changes daily and may be unstable${NC}"
           echo -e "${RED}• Can cause data corruption or system crashes${NC}"
           echo -e "${RED}• Is NOT suitable for production or important data${NC}"
           echo -e "${RED}• Has limited community support${NC}"
           echo ""
           echo -e "${GREEN}Recommended for: Experienced developers testing new features${NC}"
           echo -e "${GREEN}Better alternatives: Version 15 (stable) or Version 14 (proven)${NC}"
           echo ""
           read -p "Do you understand the risks and want to continue? (yes/no): " develop_confirm
           develop_confirm=$(echo "$develop_confirm" | tr '[:upper:]' '[:lower:]')
           
           if [[ "$develop_confirm" != "yes" && "$develop_confirm" != "y" ]]; then
               echo -e "${GREEN}Good choice! Please select a stable version.${NC}"
               continue
           else
               echo -e "${YELLOW}Proceeding with develop branch installation...${NC}"
           fi
           break;;
        *) echo -e "${RED}Invalid option. Please select a valid version.${NC}";;
    esac
done

echo -e "${GREEN}You have selected $version_choice for installation.${NC}"
echo -e "${LIGHT_BLUE}Do you wish to continue? (yes/no)${NC}"
read -p "Response: " continue_install
continue_install=$(echo "$continue_install" | tr '[:upper:]' '[:lower:]')

while [[ "$continue_install" != "yes" && "$continue_install" != "y" && "$continue_install" != "no" && "$continue_install" != "n" ]]; do
    echo -e "${RED}Invalid response. Please answer with 'yes' or 'no'.${NC}"
    echo -e "${LIGHT_BLUE}Do you wish to continue with the installation of $version_choice? (yes/no)${NC}"
    read -p "Response: " continue_install
    continue_install=$(echo "$continue_install" | tr '[:upper:]' '[:lower:]')
done

if [[ "$continue_install" == "no" || "$continue_install" == "n" ]]; then
    echo -e "${RED}Installation aborted by user.${NC}"
    exit 0
else
    echo -e "${GREEN}Proceeding with the installation of $version_choice.${NC}"
fi
sleep 2

#
# ─── STACK: ErpGenex product (ERPGENEX) vs Omnexa free apps only ──────────────────────
#
ERPGENEX_ORG="${ERPGENEX_ORG:-https://github.com/ErpGenex}"
# Release branch for ErpGenex apps is `main` (all org repos publish there).
# `develop` exists only on some repos and can lag behind — override with
# ERPGENEX_BRANCH only if you intentionally want a different branch.
ERPGENEX_BRANCH="${ERPGENEX_BRANCH:-main}"
ERPGENEX_APP="${ERPGENEX_APP:-ERPGENEX}"
ERPGENEX_PRODUCT_URL="${ERPGENEX_PRODUCT_URL:-${ERPGENEX_ORG}/${ERPGENEX_APP}.git}"
ERPGENEX_ALLOW_PRODUCT_STACK="${ERPGENEX_ALLOW_PRODUCT_STACK:-0}"

echo ""
echo -e "${LIGHT_BLUE}────────────────────────────────────────────────────────────${NC}"
echo -e "${YELLOW}Stack selection${NC}"
echo -e "  ${GREEN}Free-only${NC}) Omnexa free stack — Frappe + free Omnexa apps from GitHub ErpGenex"
echo -e "  ${GREEN}Optional${NC}) Set ERPGENEX_ALLOW_PRODUCT_STACK=1 only if you explicitly want the paid product app"
echo -e "${LIGHT_BLUE}────────────────────────────────────────────────────────────${NC}"
PRODUCT_STACK="omnexa_free"
if [[ "${ERPGENEX_ALLOW_PRODUCT_STACK}" == "1" ]]; then
    PRODUCT_STACK="with_erpgenex"
    echo -e "${YELLOW}Product stack requested explicitly via ERPGENEX_ALLOW_PRODUCT_STACK=1.${NC}"
else
    echo -e "${GREEN}Selected stack: Omnexa free apps only. ${ERPGENEX_APP} will not be installed.${NC}"
fi

bench_name="${bench_name:-frappe-bench}"

# Order matches omnexa_core REQUIRED_SITE_APPS (install_pkg/constants.py) —
# omnexa_core also auto-installs anything missing, this list just makes it explicit.
ERPGENEX_FREE_APPS=(
    omnexa_core
    omnexa_accounting
    omnexa_backup
    omnexa_customer_core
    omnexa_einvoice
    omnexa_experience
    omnexa_fixed_assets
    omnexa_hr
    omnexa_intelligence_core
    omnexa_projects_pm
    omnexa_ai_employee
    omnexa_statutory_audit
    omnexa_theme_manager
    omnexa_user_academy
    omnexa_n8n_bridge
    omnexa_setup_intelligence
    erpgenex_theme_0426
)
sleep 1

check_existing_installations

#
# ─── OS COMPATIBILITY FOR VERSION-15/16 OR DEVELOP ─────────────────────────────────────
#
if [[ "$bench_version" == "version-15" || "$bench_version" == "version-16" || "$bench_version" == "develop" ]]; then
    if [[ "$(lsb_release -si)" != "Ubuntu" && "$(lsb_release -si)" != "Debian" ]]; then
        echo -e "${RED}Your Distro is not supported for Version 15/16/Develop.${NC}"
        exit 1
    elif [[ "$(lsb_release -si)" == "Ubuntu" && "$(lsb_release -rs)" < "22.04" ]]; then
        echo -e "${RED}Your Ubuntu version is below the minimum required to support Version 15/16/Develop.${NC}"
        exit 1
    elif [[ "$(lsb_release -si)" == "Debian" && "$(lsb_release -rs)" < "12" ]]; then
        echo -e "${RED}Your Debian version is below the minimum required to support Version 15/16/Develop.${NC}"
        exit 1
    fi
fi

#
# ─── OS COMPATIBILITY FOR OLDER VERSIONS (version-13, version-14) ───────────────────────
#
if [[ "$bench_version" != "version-15" && "$bench_version" != "version-16" && "$bench_version" != "develop" ]]; then
    if [[ "$(lsb_release -si)" != "Ubuntu" && "$(lsb_release -si)" != "Debian" ]]; then
        echo -e "${RED}Your Distro is not supported for $version_choice.${NC}"
        exit 1
    elif [[ "$(lsb_release -si)" == "Ubuntu" && "$(lsb_release -rs)" > "22.04" ]]; then
        echo -e "${RED}Your Ubuntu version is not supported for $version_choice.${NC}"
        echo -e "${YELLOW}Frappe v13/v14 benches are only tested on Ubuntu up to 22.04. Use v15/v16 for Ubuntu 24.04.${NC}"
        exit 1
    elif [[ "$(lsb_release -si)" == "Debian" && "$(lsb_release -rs)" > "11" ]]; then
        echo -e "${YELLOW}Warning: Your Debian version is above the tested range for $version_choice, but we'll continue.${NC}"
        sleep 2
    fi
fi

check_os

cd "$HOME" || exit 1

#
# ─── SQL ROOT PASSWORD PROMPT ─────────────────────────────────────────────────────────
#
echo -e "${YELLOW}Now let's set some important parameters...${NC}"
sleep 1
echo -e "${YELLOW}We will need your required SQL root password${NC}"
sleep 1
sqlpasswrd=$(ask_twice "What is your required SQL root password" "true")
echo -e "\n"
sleep 1

#
# ─── SYSTEM PACKAGE UPDATES ────────────────────────────────────────────────────────────
#
echo -e "${YELLOW}Updating system packages...${NC}"
sleep 2
sudo apt update
sudo apt upgrade -y
echo -e "${GREEN}System packages updated.${NC}"
sleep 2

#
# ─── PRELIMINARY PACKAGE INSTALL ──────────────────────────────────────────────────────
#
echo -e "${YELLOW}Installing preliminary package requirements${NC}"
sleep 3
sudo apt install software-properties-common git curl whiptail cron -y

if [[ "$DISTRO" == "Ubuntu" && "$os_version" == "24.04" ]]; then

#
# ─── PRELIMINARY supervisor install fix ──────────────────────────────────────────────────────
#

echo "📦 Installing Supervisor and creating default config..."
sudo apt update
sudo apt install -y supervisor

# Create default supervisor config if missing
if [ ! -f /etc/supervisor/supervisord.conf ]; then
  sudo tee /etc/supervisor/supervisord.conf > /dev/null <<'EOF'
[unix_http_server]
file=/var/run/supervisor.sock
chmod=0700
chown="$USER":"$USER"

[supervisord]
logfile=/var/log/supervisor/supervisord.log
pidfile=/var/run/supervisord.pid
childlogdir=/var/log/supervisor

[rpcinterface:supervisor]
supervisor.rpcinterface_factory = supervisor.rpcinterface:make_main_rpcinterface

[supervisorctl]
serverurl=unix:///var/run/supervisor.sock

[include]
files = /etc/supervisor/conf.d/*.conf
EOF
fi

sudo systemctl enable supervisor
sudo systemctl restart supervisor

fi

#
# ─── PYTHON AND REDIS INSTALL ───────────────────────────────────────────────────────────
#
echo -e "${YELLOW}Installing python environment manager and other requirements...${NC}"
sleep 2

py_version=$(python3 --version 2>&1 | awk '{print $2}')
py_major=$(echo "$py_version" | cut -d '.' -f 1)
py_minor=$(echo "$py_version" | cut -d '.' -f 2)

required_python_minor=10
required_python_label="3.10"
required_python_full="3.10.11"

if [[ "$bench_version" == "version-16" ]]; then
    required_python_minor=14
    required_python_label="3.14"
    required_python_full="3.14.0"
fi

if [[ -z "$py_version" ]] || [[ "$py_major" -lt 3 ]] || [[ "$py_major" -eq 3 && "$py_minor" -lt "$required_python_minor" ]]; then
    echo -e "${LIGHT_BLUE}This system does not meet the minimum Python version for this bench (${version_choice}; Python ${required_python_label})...${NC}"
    sleep 2 
    echo -e "${YELLOW}Not to worry, we will sort it out for you${NC}"
    sleep 4
    echo -e "${YELLOW}Installing Python ${required_python_label}+...${NC}"
    sleep 2

    sudo apt -qq install build-essential zlib1g-dev libncurses5-dev libgdbm-dev libnss3-dev \
        libssl-dev libreadline-dev libffi-dev libsqlite3-dev wget libbz2-dev -y && \
    wget https://www.python.org/ftp/python/${required_python_full}/Python-${required_python_full}.tgz && \
    tar -xf Python-${required_python_full}.tgz && \
    cd Python-${required_python_full} && \
    ./configure --prefix=/usr/local --enable-optimizations --enable-shared LDFLAGS="-Wl,-rpath /usr/local/lib" && \
    make -j "$(nproc)" && \
    sudo make altinstall && \
    cd .. && \
    sudo rm -rf Python-${required_python_full} && \
    sudo rm Python-${required_python_full}.tgz && \
    pip3."${required_python_minor}" install --user --upgrade pip && \
    echo -e "${GREEN}Python${required_python_label} installation successful!${NC}"
    sleep 2
fi

echo -e "\n"
echo -e "${YELLOW}Installing additional Python packages and Redis Server${NC}"
sleep 2
sudo apt install git python3-dev python3-setuptools python3-venv python3-pip redis-server -y

#
# ─── WKHTMLTOPDF INSTALL ───────────────────────────────────────────────────────────────
#
arch=$(uname -m)
case $arch in
    x86_64) arch="amd64" ;;
    aarch64) arch="arm64" ;;
    *) echo -e "${RED}Unsupported architecture: $arch${NC}"; exit 1 ;;
esac

sudo apt install fontconfig libxrender1 xfonts-75dpi xfonts-base -y

wget https://github.com/wkhtmltopdf/packaging/releases/download/0.12.6.1-2/wkhtmltox_0.12.6.1-2.jammy_"$arch".deb && \
sudo dpkg -i wkhtmltox_0.12.6.1-2.jammy_"$arch".deb || true && \
sudo cp /usr/local/bin/wkhtmlto* /usr/bin/ && \
sudo chmod a+x /usr/bin/wk* && \
sudo rm wkhtmltox_0.12.6.1-2.jammy_"$arch".deb && \
sudo apt --fix-broken install -y && \
sudo apt install fontconfig xvfb libfontconfig xfonts-base xfonts-75dpi libxrender1 -y

echo -e "${GREEN}Done!${NC}"
sleep 1
echo -e "\n"

#
# ─── MARIADB + DEV LIBRARIES + PKG-CONFIG ─────────────────────────────────────────────
#
echo -e "${YELLOW}Now installing MariaDB and other necessary packages...${NC}"
sleep 2
sudo apt install mariadb-server mariadb-client -y

echo -e "${YELLOW}Installing MySQL/MariaDB development libraries and pkg-config...${NC}"
sleep 1
sudo apt install pkg-config default-libmysqlclient-dev -y

echo -e "${GREEN}MariaDB and development packages have been installed successfully.${NC}"
sleep 2

MARKER_FILE=~/.mysql_configured.marker
if [ ! -f "$MARKER_FILE" ]; then
    echo -e "${YELLOW}Now we'll go ahead to apply MariaDB security settings...${NC}"
    sleep 2

    sudo mysql -e "ALTER USER 'root'@'localhost' IDENTIFIED BY '$sqlpasswrd';"
    sudo mysql -u root -p"$sqlpasswrd" -e "ALTER USER 'root'@'localhost' IDENTIFIED BY '$sqlpasswrd';"
    sudo mysql -u root -p"$sqlpasswrd" -e "DELETE FROM mysql.user WHERE User='';"
    sudo mysql -u root -p"$sqlpasswrd" -e "DROP DATABASE IF EXISTS test; DELETE FROM mysql.db WHERE Db='test' OR Db='test\\_%';"
    sudo mysql -u root -p"$sqlpasswrd" -e "FLUSH PRIVILEGES;"

    echo -e "${YELLOW}...And add some settings to /etc/mysql/my.cnf:${NC}"
    sleep 2

    sudo bash -c 'cat << EOF >> /etc/mysql/my.cnf
[mysqld]
character-set-client-handshake = FALSE
character-set-server = utf8mb4
collation-server = utf8mb4_unicode_ci

[mysql]
default-character-set = utf8mb4
EOF'

    sudo service mysql restart

    touch "$MARKER_FILE"
    echo -e "${GREEN}MariaDB settings done!${NC}"
    echo -e "\n"
    sleep 1
fi

#
# ─── NVM / NODE / YARN INSTALL ─────────────────────────────────────────────────────────
#
echo -e "${YELLOW}Now to install NVM, Node, npm and yarn${NC}"
sleep 2

curl https://raw.githubusercontent.com/creationix/nvm/master/install.sh | bash

nvm_init='export NVM_DIR="$HOME/.nvm"
[ -s "$NVM_DIR/nvm.sh" ] && \. "$NVM_DIR/nvm.sh"
[ -s "$NVM_DIR/bash_completion" ] && \. "$NVM_DIR/bash_completion"'

grep -qxF 'export NVM_DIR="$HOME/.nvm"' ~/.profile 2>/dev/null || echo "$nvm_init" >> ~/.profile
grep -qxF 'export NVM_DIR="$HOME/.nvm"' ~/.bashrc 2>/dev/null || echo "$nvm_init" >> ~/.bashrc

export NVM_DIR="$HOME/.nvm"
[ -s "$NVM_DIR/nvm.sh" ] && \. "$NVM_DIR/nvm.sh"
[ -s "$NVM_DIR/bash_completion" ] && \. "$NVM_DIR/bash_completion"


if [[ "$bench_version" == "version-16" ]]; then
    nvm install 24
    nvm alias default 24
    node_version="24"
elif [[ "$DISTRO" == "Ubuntu" && "$os_version" == "24.04" ]]; then
    nvm install 20
    nvm alias default 20
    node_version="20"
elif [[ "$bench_version" == "version-15" || "$bench_version" == "develop" ]]; then
    nvm install 18
    nvm alias default 18
    node_version="18"
else
    nvm install 16
    nvm alias default 16
    node_version="16"
fi

npm install -g yarn@1.22.19

echo -e "${GREEN}nvm and Node (v${node_version}) have been installed and aliased as default.${NC}"
echo -e "${GREEN}Yarn v$(yarn --version) (Classic) installed globally.${NC}"
sleep 2

if [[ -z "$py_version" ]] || [[ "$py_major" -lt 3 ]] || [[ "$py_major" -eq 3 && "$py_minor" -lt "$required_python_minor" ]]; then
    export PATH="/usr/local/bin:${PATH}"
fi

#
# ─── BENCH INSTALL ───────────────────────────────────────────────────────────────────────
#
echo -e "${YELLOW}Now let's install bench${NC}"
sleep 2

externally_managed_file=$(find /usr/lib/python3.*/EXTERNALLY-MANAGED 2>/dev/null || true)
if [[ -n "$externally_managed_file" ]]; then
    sudo python3 -m pip config --global set global.break-system-packages true
fi

sudo apt install python3-pip -y
sudo pip3 install frappe-bench

export NVM_DIR="$HOME/.nvm"
[ -s "$NVM_DIR/nvm.sh" ] && \. "$NVM_DIR/nvm.sh"
nvm use default

echo -e "${YELLOW}Initialising bench in $bench_name folder.${NC}"
echo -e "${LIGHT_BLUE}If you get a restart failed, don't worry, we will resolve that later.${NC}"
read -p "Enter a name for your bench folder (default: frappe-bench): " bench_name
bench_name=${bench_name:-frappe-bench}
bench init "$bench_name" --version "$bench_version" --verbose

# bench init clones upstream frappe/frappe. ERPGenex ships a fork
# (ErpGenex/frappe@version-15) carrying ERPGenex-specific patches
# (business-code link search, DocType JSON consolidation, onboarding
# artifacts). Point apps/frappe at the fork so new servers match
# production exactly. Other versions keep upstream — no fork branch exists.
if [[ "$bench_version" == "version-15" ]]; then
    # bench init clones frappe with remote name `upstream` (no `origin`),
    # so `git remote set-url origin` fails on a fresh bench. Add-or-set.
    if (cd "$bench_name/apps/frappe" && \
        { git remote get-url origin >/dev/null 2>&1 \
            && git remote set-url origin "https://github.com/ErpGenex/frappe.git" \
            || git remote add origin "https://github.com/ErpGenex/frappe.git"; } && \
        git fetch origin version-15 --quiet && \
        git reset --hard origin/version-15 --quiet); then
        echo -e "${GREEN}apps/frappe pointed at ErpGenex/frappe@version-15 fork.${NC}"
    else
        echo -e "${YELLOW}⚠ Could not switch apps/frappe to ErpGenex fork — keeping upstream frappe.${NC}"
    fi
fi

echo -e "${GREEN}Bench installation complete!${NC}"
sleep 1

#
# ─── ERPGENEX: fetch free apps (before new-site install-app) ─────────────────────────
#
if [[ "${PRODUCT_STACK}" == "omnexa_free" ]]; then
    echo -e "${YELLOW}ErpGenex: fetching free apps from ${ERPGENEX_ORG} (branch ${ERPGENEX_BRANCH})...${NC}"
    cd "$HOME/$bench_name" || exit 1
    export NVM_DIR="$HOME/.nvm"
    [ -s "$NVM_DIR/nvm.sh" ] && \. "$NVM_DIR/nvm.sh"
    nvm use default
    for app in "${ERPGENEX_FREE_APPS[@]}"; do
        if [[ -d "apps/$app" ]]; then
            echo -e "${GREEN}✓ ${app} already under apps/${NC}"
        else
            echo -e "${YELLOW}→ bench get-app ${ERPGENEX_ORG}/${app}.git --branch ${ERPGENEX_BRANCH}${NC}"
            if ! bench get-app "${ERPGENEX_ORG}/${app}.git" --branch "$ERPGENEX_BRANCH"; then
                echo -e "${RED}⚠ bench get-app failed for ${app}. Fix network/repo then run manually from ${HOME}/${bench_name}:${NC}"
                echo -e "${LIGHT_BLUE}  bench get-app ${ERPGENEX_ORG}/${app}.git --branch ${ERPGENEX_BRANCH}${NC}"
            fi
        fi
    done
    echo -e "${GREEN}ErpGenex app fetch step finished.${NC}"
    cd "$HOME" || true
    sleep 1
fi

#
# ─── NEW SITE CREATION ─────────────────────────────────────────────────────────────────
#
echo -e "${YELLOW}Preparing for Production installation. This could take a minute... or two so please be patient.${NC}"
read -p "Enter the site name (FQDN for SSL, or any safe label for port-based use): " site_name_input
site_name=$(normalize_site_name "$site_name_input")
echo -e "${GREEN}Using site name: ${site_name}${NC}"
if is_ip_address "$site_name"; then
    echo -e "${YELLOW}IP-based site name detected. SSL via certbot will be skipped unless you provide a domain name.${NC}"
fi
sleep 1

# Resume guard: `bench new-site` fails hard if the site DB already exists.
# If the site directory is already present, offer to reuse it and continue
# with app installation instead of aborting (or forcing a destructive drop).
SITE_EXISTS=false
if [[ -d "$HOME/$bench_name/sites/$site_name" ]]; then
    echo -e "${YELLOW}⚠ Site '$site_name' already exists under $bench_name/sites/.${NC}"
    read -p "Reuse the existing site and continue with app installation? (yes/no): " reuse_site
    reuse_site=$(echo "$reuse_site" | tr '[:upper:]' '[:lower:]')
    if [[ "$reuse_site" == "yes" || "$reuse_site" == "y" ]]; then
        SITE_EXISTS=true
        echo -e "${GREEN}Reusing existing site '$site_name' — skipping new-site.${NC}"
    else
        echo -e "${RED}Aborting. Remove the existing site manually (bench drop-site) if you want a fresh install.${NC}"
        exit 1
    fi
fi

if [[ "$SITE_EXISTS" == "false" ]]; then
adminpasswrd=$(ask_twice "Enter the Administrator password" "true")
echo -e "\n"
sleep 2
echo -e "${YELLOW}Now setting up your site. This might take a few minutes. Please wait...${NC}"
sleep 1

cd "$bench_name" && \
sudo chmod -R o+rx "$(echo $HOME)"

bench new-site "$site_name" \
  --db-root-username root \
  --db-root-password "$sqlpasswrd" \
  --admin-password "$adminpasswrd"

if [[ "$bench_version" == "version-15" || "$bench_version" == "version-16" || "$bench_version" == "develop" ]]; then
    echo -e "${YELLOW}Starting Redis instances for $bench_version (queue, cache, and socketio)...${NC}"
    sleep 1
    redis-server --port 11000 --daemonize yes --bind 127.0.0.1
    redis-server --port 12000 --daemonize yes --bind 127.0.0.1
    redis-server --port 13000 --daemonize yes --bind 127.0.0.1
    echo -e "${GREEN}Redis instances started for $bench_version.${NC}"
    sleep 1
fi
fi

#
# ─── Omnexa free: remove bundled ERP/product apps if present, then install free apps ───
#
if [[ "${PRODUCT_STACK}" == "omnexa_free" ]]; then
    echo -e "${YELLOW}ErpGenex: preparing site ${site_name} (Omnexa free stack — no ${ERPGENEX_APP})...${NC}"
    cd "$HOME/$bench_name" || exit 1
    export NVM_DIR="$HOME/.nvm"
    [ -s "$NVM_DIR/nvm.sh" ] && \. "$NVM_DIR/nvm.sh"
    nvm use default

    list_apps_out=$(bench --site "$site_name" list-apps 2>/dev/null || true)
    for remove_app in erpnext "$ERPGENEX_APP"; do
        if echo "$list_apps_out" | grep -Fxq "$remove_app"; then
            echo -e "${YELLOW}Removing ${remove_app} from site (per Omnexa free stack)...${NC}"
            bench --site "$site_name" uninstall-app "$remove_app" --yes --no-backup || true
            list_apps_out=$(bench --site "$site_name" list-apps 2>/dev/null || true)
        fi
    done

    echo -e "${YELLOW}Setting omnexa_platform and installing free apps in dependency order...${NC}"
    bench --site "$site_name" set-config omnexa_platform erpgenex

    for app in "${ERPGENEX_FREE_APPS[@]}"; do
        if [[ ! -d "apps/$app" ]]; then
            echo -e "${RED}⚠ Skipping ${app} — not found under apps/. Run: bench get-app ${ERPGENEX_ORG}/${app}.git --branch ${ERPGENEX_BRANCH}${NC}"
            continue
        fi
        echo -e "${LIGHT_BLUE}→ bench --site ${site_name} install-app ${app}${NC}"
        bench --site "$site_name" install-app "$app" || {
            echo -e "${RED}⚠ install-app ${app} failed — check required_apps / logs.${NC}"
        }
    done

    echo -e "${YELLOW}Running migrate, build, clear-cache...${NC}"
    # Non-fatal: a failed migrate must not abort before production setup
    # (supervisor/nginx/socketio/scheduler) runs — services being down is a
    # common cause and they are only configured later in this script.
    if ! bench --site "$site_name" migrate; then
        echo -e "${RED}⚠ migrate failed — continuing to production setup so services can be configured.${NC}"
        echo -e "${YELLOW}  After services are up, re-run: bench --site ${site_name} migrate${NC}"
    fi
    bench build || true
    bench --site "$site_name" clear-cache || true
    echo -e "${GREEN}ErpGenex free stack installed on ${site_name}.${NC}"
    cd "$HOME" || true
    sleep 1
fi

if [[ "${PRODUCT_STACK}" == "with_erpgenex" ]]; then
    cd "$HOME/$bench_name" || exit 1
    export NVM_DIR="$HOME/.nvm"
    [ -s "$NVM_DIR/nvm.sh" ] && \. "$NVM_DIR/nvm.sh"
    nvm use default
    echo -e "${LIGHT_BLUE}Would you like to install ${ERPGENEX_APP} from ${ERPGENEX_PRODUCT_URL}? (yes/no)${NC}"
    read -p "Response: " erpgenex_install_choice
    erpgenex_install_choice=$(echo "$erpgenex_install_choice" | tr '[:upper:]' '[:lower:]')

    case "$erpgenex_install_choice" in
        "yes"|"y")
            sleep 2
            if bench get-app "$ERPGENEX_PRODUCT_URL" --branch "$bench_version"; then
                bench --site "$site_name" install-app "$ERPGENEX_APP"
            elif bench get-app "$ERPGENEX_PRODUCT_URL" --branch "$ERPGENEX_BRANCH"; then
                bench --site "$site_name" install-app "$ERPGENEX_APP"
            else
                echo -e "${RED}bench get-app failed for ${ERPGENEX_APP}. Try another branch (env ERPGENEX_BRANCH) or install manually.${NC}"
            fi
            sleep 1
            ;;
    esac
else
    echo -e "${GREEN}Omnexa free stack selected — ${ERPGENEX_APP} install prompt skipped.${NC}"
fi

#
# omnexa_core setup wizard expects DocType "GL Account" from omnexa_accounting — ensure it is installed.
#
cd "$HOME/$bench_name" || exit 1
export NVM_DIR="$HOME/.nvm"
[ -s "$NVM_DIR/nvm.sh" ] && \. "$NVM_DIR/nvm.sh"
nvm use default
if bench --site "$site_name" list-apps 2>/dev/null | grep -qx 'omnexa_core'; then
    if ! bench --site "$site_name" list-apps 2>/dev/null | grep -qx 'omnexa_accounting'; then
        echo -e "${YELLOW}omnexa_core is installed without omnexa_accounting (GL Account lives there). Fetching/installing omnexa_accounting...${NC}"
        if [[ ! -d "apps/omnexa_accounting" ]]; then
            if ! bench get-app "${ERPGENEX_ORG}/omnexa_accounting.git" --branch "$ERPGENEX_BRANCH"; then
                bench get-app "${ERPGENEX_ORG}/omnexa_accounting.git" --branch "$bench_version" || true
            fi
        fi
        if [[ -d "apps/omnexa_accounting" ]]; then
            if bench --site "$site_name" install-app omnexa_accounting; then
                bench --site "$site_name" migrate
                bench --site "$site_name" clear-cache || true
                echo -e "${GREEN}omnexa_accounting installed — you can continue the Setup Wizard.${NC}"
            else
                echo -e "${RED}install-app omnexa_accounting failed. On the server run:${NC}"
                echo -e "${LIGHT_BLUE}  cd ~/${bench_name} && bench --site ${site_name} install-app omnexa_accounting && bench --site ${site_name} migrate${NC}"
            fi
        else
            echo -e "${RED}apps/omnexa_accounting not found. Clone ${ERPGENEX_ORG}/omnexa_accounting.git then install + migrate.${NC}"
        fi
    fi
fi

# Remaining steps assume we are inside the bench directory.
cd "$HOME/$bench_name" || exit 1
export NVM_DIR="$HOME/.nvm"
[ -s "$NVM_DIR/nvm.sh" ] && \. "$NVM_DIR/nvm.sh"
nvm use default

python_version=$(python3 -c "import sys; print(f'{sys.version_info.major}.{sys.version_info.minor}')")
bench_module_dir=$(python3 -c "import bench, os; print(os.path.dirname(bench.__file__))" 2>/dev/null || true)
playbook_file=""

if [[ -n "$bench_module_dir" ]]; then
    playbook_file="$bench_module_dir/playbooks/roles/mariadb/tasks/main.yml"
fi

if [[ -z "$playbook_file" || ! -f "$playbook_file" ]]; then
    playbook_file="/usr/local/lib/python${python_version}/dist-packages/bench/playbooks/roles/mariadb/tasks/main.yml"
    if [[ ! -f "$playbook_file" ]]; then
        playbook_file="/usr/local/lib/python${python_version}/site-packages/bench/playbooks/roles/mariadb/tasks/main.yml"
    fi
fi

if [[ -f "$playbook_file" ]]; then
    sudo sed -i 's/- include: /- include_tasks: /g' "$playbook_file"
else
    echo -e "${YELLOW}Could not locate bench MariaDB playbook to patch include_tasks. Skipping.${NC}"
fi

echo -e "${LIGHT_BLUE}Would you like to continue with production install? (yes/no)${NC}"
read -p "Response: " continue_prod
continue_prod=$(echo "$continue_prod" | tr '[:upper:]' '[:lower:]')

case "$continue_prod" in
    "yes"|"y")
        echo -e "${YELLOW}Installing packages and dependencies for Production...${NC}"
        sleep 2

        if [[ "$DISTRO" == "Ubuntu" && "$os_version" == "24.04" ]]; then
	        echo "🔧 Patching Ansible nginx vhosts condition..."
	        sudo sed -i 's/when: nginx_vhosts/when: nginx_vhosts | length > 0/' \
	        /usr/local/lib/python3.12/dist-packages/bench/playbooks/roles/nginx/tasks/vhosts.yml

	        echo "🧹 Fixing nginx PID permissions before reload..."

	        # Install nginx if it's not already installed
	        if ! dpkg -s nginx >/dev/null 2>&1; then
	          echo "📦 Nginx not found. Installing it now..."
	          sudo apt update && sudo apt install -y nginx
	        fi

	        # Stop nginx if running
	        sudo systemctl stop nginx 2>/dev/null || true

	        # Clean up stale PID file
	        sudo rm -f /var/run/nginx.pid || true

	        # Ensure permissions on /var/run are correct
	        sudo chown root:root /var/run

	        # Remove default site if exists
	        sudo rm -f /etc/nginx/sites-enabled/default || true

	        # Start nginx now that it's installed
	        sudo systemctl start nginx

	        # Test nginx configuration (will fail if bench hasn’t generated it yet — that’s fine)
	        sudo nginx -t || true
        fi
        
        yes | sudo bench setup production "$USER" && \
        echo -e "${YELLOW}Applying necessary permissions to supervisor...${NC}"
        sleep 1

        FILE="/etc/supervisor/supervisord.conf"
        SEARCH_PATTERN="chown=$USER:$USER"

        if grep -q "$SEARCH_PATTERN" "$FILE"; then
            echo -e "${YELLOW}User ownership already exists for supervisord. Updating it...${NC}"
            sudo sed -i "/chown=.*/c $SEARCH_PATTERN" "$FILE"
        else
            echo -e "${YELLOW}User ownership does not exist for supervisor. Adding it...${NC}"
            sudo sed -i "5a $SEARCH_PATTERN" "$FILE"
        fi

        sudo service supervisor restart && \
        yes | sudo bench setup production "$USER" && \
        echo -e "${YELLOW}Enabling Scheduler...${NC}"
        sleep 1

        bench --site "$site_name" scheduler enable && \
        bench --site "$site_name" scheduler resume

        if [[ "$bench_version" == "version-15" || "$bench_version" == "version-16" || "$bench_version" == "develop" ]]; then
            echo -e "${YELLOW}Setting up Socketio, Redis and Supervisor for $bench_version...${NC}"
            sleep 1
            bench setup socketio
            yes | bench setup supervisor
            bench setup redis
            sudo supervisorctl reload
        fi

        echo -e "${YELLOW}Restarting bench to apply all changes and optimizing environment permissions.${NC}"
        sleep 1

        sudo chmod 755 "$(echo $HOME)"
        
        echo -e "${YELLOW}Configuring Redis services...${NC}"
        sudo systemctl restart redis-server
        sleep 2
        
        if ! sudo supervisorctl restart all; then
            echo -e "${YELLOW}Warning: supervisorctl restart all reported errors. Some services (often Redis) may have failed to spawn.${NC}"
            echo -e "${YELLOW}You can retry later with: sudo supervisorctl restart all${NC}"
        fi
        sleep 3

        printf "${GREEN}Production setup complete! "
        printf '\xF0\x9F\x8E\x86'
        printf "${NC}\n"
        sleep 3

        #
        # ─── ADDITIONAL APPS INSTALL SECTION ────────────────────────────────
        #
        echo -e "${LIGHT_BLUE}Would you like to install additional Frappe apps? (yes/no)${NC}"
        read -p "Response: " extra_apps_install
        extra_apps_install=$(echo "$extra_apps_install" | tr '[:upper:]' '[:lower:]')

        case "$extra_apps_install" in
            "yes"|"y")
                echo ""
                echo -e "${YELLOW}⚠️  Additional Apps Installation${NC}"
                echo -e "${LIGHT_BLUE}Note: App compatibility may vary. Some apps might fail to install${NC}"
                echo -e "${LIGHT_BLUE}due to version mismatches or missing dependencies.${NC}"
                echo ""
                echo -e "${GREEN}Apps courtesy of awesome-frappe by Gavin D'Souza (@gavindsouza)${NC}"
                echo -e "${GREEN}Repository: https://github.com/gavindsouza/awesome-frappe${NC}"
                echo ""
                read -p "Continue with app installation? (yes/no): " apps_confirm
                apps_confirm=$(echo "$apps_confirm" | tr '[:upper:]' '[:lower:]')
                
                if [[ "$apps_confirm" != "yes" && "$apps_confirm" != "y" ]]; then
                    echo -e "${GREEN}Apps installation cancelled.${NC}"
                else
                    echo -e "${GREEN}Proceeding with additional apps installation...${NC}"
                    echo ""
                    if [[ "$bench_version" == "version-16" ]]; then
                        echo -e "${YELLOW}⚠️  Frappe / bench v16 caveat:${NC}"
                        echo -e "${YELLOW}Apps not developed by Frappe are not tested on v16 yet. Install at your own risk.${NC}"
                        echo ""
                    fi
                    
                    echo -e "${YELLOW}Fetching available apps from awesome-frappe repository...${NC}"
                tmp_dir=$(mktemp -d)
                
                if ! git clone https://github.com/gavindsouza/awesome-frappe.git "$tmp_dir" --depth 1 2>/dev/null; then
                    echo -e "${RED}Failed to clone awesome-frappe repository. Skipping additional apps installation.${NC}"
                    rm -rf "$tmp_dir"
                else
                    if [[ ! -f "$tmp_dir/README.md" ]]; then
                        echo -e "${RED}README.md not found in awesome-frappe repository. Skipping additional apps installation.${NC}"
                        rm -rf "$tmp_dir"
                    else
                        mapfile -t raw_entries < <(
                            {
                                grep -oE '\[([^]]+)\]\(https://github\.com/[^)]*\)' "$tmp_dir/README.md" 2>/dev/null || true
                                grep -oE '\[([^]]+)\]\(https://frappecloud\.com/marketplace/[^)]*\)' "$tmp_dir/README.md" 2>/dev/null || true
                                grep -oE '\[([^]]+)\]\(https://frappe\.io/[^)]*\)' "$tmp_dir/README.md" 2>/dev/null || true
                                
                                echo "[Frappe HR](https://github.com/frappe/hrms.git)"
                                echo "[Frappe LMS](https://github.com/frappe/lms.git)"
                                echo "[Frappe CRM](https://github.com/frappe/crm.git)"
                                echo "[Frappe Helpdesk](https://github.com/frappe/helpdesk.git)"
                                echo "[Frappe Builder](https://github.com/frappe/builder.git)"
                                echo "[Frappe Drive](https://github.com/frappe/drive.git)"
                                echo "[Frappe Gameplan](https://github.com/frappe/gameplan.git)"
                            } | sort -u
                        )

                        if [ "${#raw_entries[@]}" -eq 0 ]; then
                            echo -e "${RED}No GitHub repository links found in awesome-frappe README. Skipping.${NC}"
                            rm -rf "$tmp_dir"
                        else
                            declare -a display_names=()
                            declare -a repo_names=()
                            declare -a url_array=()
                            
                            if [[ "$bench_version" == "version-15" || "$bench_version" == "version-16" || "$bench_version" == "develop" ]]; then
                                echo -e "${YELLOW}Checking app compatibility with $bench_version...${NC}"
                                echo -e "${LIGHT_BLUE}This may take a moment, please wait...${NC}"
                                
                                total_apps=${#raw_entries[@]}
                                current_app=0
                                compatible_count=0
                                
                                for entry in "${raw_entries[@]}"; do
                                    current_app=$((current_app + 1))
                                    
                                    echo -ne "\r${LIGHT_BLUE}Progress: $current_app/$total_apps apps checked...${NC}"
                                    
                                    display_name=$(echo "$entry" | sed -E 's/\[([^]]+)\]\(.*/\1/')
                                    
                                    url=$(echo "$entry" | sed -E 's/.*\(([^)]+)\).*/\1/')
                                    
                                    repo_url=""
                                    repo_name=""
                                    
                                    if [[ "$url" =~ ^https://github\.com/[^/]+/[^/]+/?$ ]]; then
                                        repo_url="$url"
                                        if [[ ! "$repo_url" =~ \.git$ ]]; then
                                            repo_url="${repo_url}.git"
                                        fi
                                        repo_name=$(basename "$repo_url" .git)
                                    elif [[ "$url" =~ ^https://frappecloud\.com/marketplace/ ]] || [[ "$url" =~ ^https://github\.com/frappe/ ]]; then
                                        case "$display_name" in
                                            "Frappe HR"|"HRMS")
                                                repo_url="https://github.com/frappe/hrms.git"
                                                repo_name="hrms"
                                                ;;
                                            "Frappe LMS")
                                                repo_url="https://github.com/frappe/lms.git"
                                                repo_name="lms"
                                                ;;
                                            "Frappe CRM")
                                                repo_url="https://github.com/frappe/crm.git"
                                                repo_name="crm"
                                                ;;
                                            "Frappe Helpdesk")
                                                repo_url="https://github.com/frappe/helpdesk.git"
                                                repo_name="helpdesk"
                                                ;;
                                            "Frappe Builder")
                                                repo_url="https://github.com/frappe/builder.git"
                                                repo_name="builder"
                                                ;;
                                            "Frappe Drive")
                                                repo_url="https://github.com/frappe/drive.git"
                                                repo_name="drive"
                                                ;;
                                            "Frappe Gameplan")
                                                repo_url="https://github.com/frappe/gameplan.git"
                                                repo_name="gameplan"
                                                ;;
                                            *)
                                                if [[ "$url" =~ ^https://github\.com/ ]]; then
                                                    repo_url="$url"
                                                    if [[ ! "$repo_url" =~ \.git$ ]]; then
                                                        repo_url="${repo_url}.git"
                                                    fi
                                                    repo_name=$(basename "$repo_url" .git)
                                                else
                                                    continue
                                                fi
                                                ;;
                                        esac
                                    else
                                        continue
                                    fi
                                    
                                    if [[ "$repo_name" == ".git" || "$repo_name" == "" ]]; then
                                        continue
                                    fi
                                    
                                    repo_check_dir=$(mktemp -d)
                                    
                                    if git clone "$repo_url" "$repo_check_dir" --depth 1 --quiet 2>/dev/null; then
                                        if [[ -f "$repo_check_dir/pyproject.toml" ]]; then
                                            display_names+=("$display_name")
                                            repo_names+=("$repo_name")
                                            url_array+=("$repo_url")
                                            compatible_count=$((compatible_count + 1))
                                        fi
                                    fi
                                    
                                    rm -rf "$repo_check_dir"
                                done
                                
                                echo -e "\r${GREEN}✓ Compatibility check complete: $compatible_count/$total_apps apps are compatible with $bench_version${NC}"
                                
                            else
                                echo -e "${YELLOW}Processing available apps for $bench_version...${NC}"
                                
                                for entry in "${raw_entries[@]}"; do
                                    display_name=$(echo "$entry" | sed -E 's/\[([^]]+)\]\(.*/\1/')
                                    
                                    url=$(echo "$entry" | sed -E 's/.*\(([^)]+)\).*/\1/')
                                    
                                    repo_url=""
                                    repo_name=""
                                    
                                    if [[ "$url" =~ ^https://github\.com/[^/]+/[^/]+/?$ ]]; then
                                        repo_url="$url"
                                        if [[ ! "$repo_url" =~ \.git$ ]]; then
                                            repo_url="${repo_url}.git"
                                        fi
                                        repo_name=$(basename "$repo_url" .git)
                                    elif [[ "$url" =~ ^https://frappecloud\.com/marketplace/ ]] || [[ "$url" =~ ^https://github\.com/frappe/ ]]; then
                                        case "$display_name" in
                                            "Frappe HR"|"HRMS")
                                                repo_url="https://github.com/frappe/hrms.git"
                                                repo_name="hrms"
                                                ;;
                                            "Frappe LMS")
                                                repo_url="https://github.com/frappe/lms.git"
                                                repo_name="lms"
                                                ;;
                                            "Frappe CRM")
                                                repo_url="https://github.com/frappe/crm.git"
                                                repo_name="crm"
                                                ;;
                                            "Frappe Helpdesk")
                                                repo_url="https://github.com/frappe/helpdesk.git"
                                                repo_name="helpdesk"
                                                ;;
                                            "Frappe Builder")
                                                repo_url="https://github.com/frappe/builder.git"
                                                repo_name="builder"
                                                ;;
                                            "Frappe Drive")
                                                repo_url="https://github.com/frappe/drive.git"
                                                repo_name="drive"
                                                ;;
                                            "Frappe Gameplan")
                                                repo_url="https://github.com/frappe/gameplan.git"
                                                repo_name="gameplan"
                                                ;;
                                            *)
                                                if [[ "$url" =~ ^https://github\.com/ ]]; then
                                                    repo_url="$url"
                                                    if [[ ! "$repo_url" =~ \.git$ ]]; then
                                                        repo_url="${repo_url}.git"
                                                    fi
                                                    repo_name=$(basename "$repo_url" .git)
                                                else
                                                    continue
                                                fi
                                                ;;
                                        esac
                                    else
                                        continue
                                    fi
                                    
                                    if [[ "$repo_name" == ".git" || "$repo_name" == "" ]]; then
                                        continue
                                    fi
                                    
                                    display_names+=("$display_name")
                                    repo_names+=("$repo_name")
                                    url_array+=("$repo_url")
                                done
                                
                                echo -e "${GREEN}✓ Found ${#display_names[@]} apps available for $bench_version${NC}"
                            fi

                            declare -a unique_display_names=()
                            declare -a unique_repo_names=()
                            declare -a unique_urls=()
                            declare -A seen_repos=()
                            
                            for i in "${!repo_names[@]}"; do
                                if [[ -z "${seen_repos[${repo_names[$i]}]}" ]]; then
                                    seen_repos["${repo_names[$i]}"]=1
                                    unique_display_names+=("${display_names[$i]}")
                                    unique_repo_names+=("${repo_names[$i]}")
                                    unique_urls+=("${url_array[$i]}")
                                fi
                            done

                            declare -a sorted_indices=()
                            readarray -t sorted_indices < <(
                                for i in "${!unique_display_names[@]}"; do
                                    echo "$i ${unique_display_names[$i]}"
                                done | sort -k2 | cut -d' ' -f1
                            )

                            declare -a final_display_names=()
                            declare -a final_repo_names=()
                            declare -a final_urls=()
                            
                            for i in "${sorted_indices[@]}"; do
                                final_display_names+=("${unique_display_names[$i]}")
                                final_repo_names+=("${unique_repo_names[$i]}")
                                final_urls+=("${unique_urls[$i]}")
                            done

                            display_names=("${final_display_names[@]}")
                            repo_names=("${final_repo_names[@]}")
                            url_array=("${final_urls[@]}")

                            if [ "${#display_names[@]}" -eq 0 ]; then
                                if [[ "$bench_version" == "version-15" || "$bench_version" == "version-16" || "$bench_version" == "develop" ]]; then
                                    echo -e "${RED}No apps with pyproject.toml found that are compatible with $bench_version.${NC}"
                                    echo -e "${YELLOW}v15/v16/develop benches expect apps to ship a pyproject.toml.${NC}"
                                else
                                    echo -e "${RED}No valid Frappe apps found in awesome-frappe README.${NC}"
                                fi
                                rm -rf "$tmp_dir"
                            else
                                if [[ "$bench_version" == "version-15" || "$bench_version" == "version-16" || "$bench_version" == "develop" ]]; then
                                    echo -e "${GREEN}Found ${#display_names[@]} compatible apps with pyproject.toml for $bench_version.${NC}"
                                else
                                    echo -e "${GREEN}Found ${#display_names[@]} available apps for $bench_version.${NC}"
                                fi

                                terminal_height=$(tput lines 2>/dev/null || echo 24)
                                terminal_width=$(tput cols 2>/dev/null || echo 80)
                                
                                max_dialog_height=$((terminal_height - 4))
                                max_dialog_width=$((terminal_width - 10))
                                
                                max_display_len=0
                                for name in "${display_names[@]}"; do
                                    if (( ${#name} > 50 )); then
                                        name="${name:0:47}..."
                                    fi
                                    if (( ${#name} > max_display_len )); then
                                        max_display_len=${#name}
                                    fi
                                done
                                
                                dialog_width=$((max_display_len + 25))
                                if (( dialog_width < 60 )); then
                                    dialog_width=60
                                elif (( dialog_width > max_dialog_width )); then
                                    dialog_width=$max_dialog_width
                                fi
                                
                                item_count=${#display_names[@]}
                                dialog_height=$((item_count + 8))
                                if (( dialog_height > max_dialog_height )); then
                                    dialog_height=$max_dialog_height
                                fi

                                OPTIONS=()
                                for i in "${!display_names[@]}"; do
                                    display_name="${display_names[$i]}"
                                    
                                    if (( ${#display_name} > 50 )); then
                                        display_name="${display_name:0:47}..."
                                    fi
                                    
                                    OPTIONS+=("$display_name" "" OFF)
                                done

                                CHOICES=$(whiptail --title "Additional Frappe Apps (${#display_names[@]} available)" \
                                    --checklist "Choose apps to install (Space=toggle, Enter=confirm):" \
                                    "$dialog_height" "$dialog_width" "$((dialog_height - 8))" \
                                    "${OPTIONS[@]}" 3>&1 1>&2 2>&3) || {
                                    echo -e "${RED}No apps selected or dialog cancelled. Skipping additional apps installation.${NC}"
                                    rm -rf "$tmp_dir"
                                }

                                if [ -z "$CHOICES" ]; then
                                    echo -e "${RED}No apps selected. Skipping additional apps installation.${NC}"
                                    rm -rf "$tmp_dir"
                                else
                                    eval "selected_display_names=($CHOICES)"

                                    echo -e "${GREEN}Selected ${#selected_display_names[@]} apps for installation.${NC}"

                                    installation_errors=()
                                    successful_installations=()
                                    
                                    for selected_display_name in "${selected_display_names[@]}"; do
                                        selected_repo=""
                                        selected_url=""
                                        
                                        for idx in "${!display_names[@]}"; do
                                            if [[ "${display_names[$idx]}" == "$selected_display_name" ]]; then
                                                selected_repo="${repo_names[$idx]}"
                                                selected_url="${url_array[$idx]}"
                                                break
                                            fi
                                        done

                                        if [[ -z "$selected_url" ]]; then
                                            echo -e "${RED}Could not find URL for \"$selected_display_name\". Skipping.${NC}"
                                            installation_errors+=("$selected_display_name: URL not found")
                                            continue
                                        fi

                                        echo -e "${YELLOW}Installing \"$selected_display_name\" ($selected_repo)...${NC}"
                                        echo -e "${LIGHT_BLUE}Repository: $selected_url${NC}"

                                        echo -e "${YELLOW}Step 1/2: Downloading app...${NC}"
                                        
                                        echo -e "${LIGHT_BLUE}🔄 Detecting optimal branch for $selected_repo...${NC}"
                                        best_branch=$(detect_best_branch "$selected_url" "$bench_version" "$selected_repo")
                                        
                                        if [[ -z "$best_branch" ]]; then
                                            echo -e "${RED}⚠ Could not detect any branches for $selected_repo. Skipping.${NC}"
                                            installation_errors+=("$selected_display_name: No branches detected")
                                            continue
                                        fi
                                        
                                        echo -e "${GREEN}📌 Will install using branch: $best_branch${NC}"
                                        echo ""
                                        
                                        download_success=false
                                        
                                        echo -e "${YELLOW}🔽 Downloading from branch '$best_branch'...${NC}"
                                        if bench get-app "$selected_url" --branch "$best_branch" --skip-assets 2>/tmp/bench_error_$$.log; then
                                            download_success=true
                                            echo -e "${GREEN}✅ Successfully downloaded \"$selected_display_name\" from branch '$best_branch'.${NC}"
                                        else
                                            echo -e "${RED}❌ Failed to download from branch '$best_branch'.${NC}"
                                            if [[ -f /tmp/bench_error_$$.log ]]; then
                                                echo -e "${LIGHT_BLUE}Error details:${NC}"
                                                tail -2 /tmp/bench_error_$$.log
                                            fi
                                        fi
                                        
                                        if [ "$download_success" = true ]; then
                                            echo -e "${YELLOW}Step 2/2: Installing to site...${NC}"
                                            app_installed=false
                                            
                                            app_dir="apps/$selected_repo"
                                            setup_py_path="$app_dir/setup.py"
                                            
                                            if [[ -f "$setup_py_path" ]]; then
                                                extracted_app_name=$(extract_app_name_from_setup "$setup_py_path")
                                                
                                                if [[ -n "$extracted_app_name" ]]; then
                                                    echo -e "${LIGHT_BLUE}Found app name in setup.py: \"$extracted_app_name\"${NC}"
                                                    if bench --site "$site_name" install-app "$extracted_app_name" 2>/dev/null; then
                                                        echo -e "${GREEN}✓ Successfully installed using setup.py name.${NC}"
                                                        successful_installations+=("$selected_display_name (branch: $best_branch)")
                                                        app_installed=true
                                                    else
                                                        echo -e "${YELLOW}⚠ Setup.py name failed, trying alternatives...${NC}"
                                                    fi
                                                else
                                                    echo -e "${YELLOW}⚠ Could not extract name from setup.py, trying alternatives...${NC}"
                                                fi
                                            fi
                                            
                                            if [[ "$app_installed" == false ]]; then
                                                echo -e "${LIGHT_BLUE}Trying repo name: \"$selected_repo\"${NC}"
                                                if bench --site "$site_name" install-app "$selected_repo" 2>/dev/null; then
                                                    echo -e "${GREEN}✓ Successfully installed using repo name.${NC}"
                                                    successful_installations+=("$selected_display_name (branch: $best_branch)")
                                                    app_installed=true
                                                fi
                                            fi
                                            
                                            if [[ "$app_installed" == false ]]; then
                                                transformed_name=$(echo "$selected_repo" | sed -E 's/^(frappe[-_]?|erpnext[-_]?)//' | tr '-' '_' | tr '[:upper:]' '[:lower:]')
                                                
                                                if [[ "$transformed_name" != "$selected_repo" ]]; then
                                                    echo -e "${LIGHT_BLUE}Trying transformed name: \"$transformed_name\"${NC}"
                                                    if bench --site "$site_name" install-app "$transformed_name" 2>/dev/null; then
                                                        echo -e "${GREEN}✓ Successfully installed using transformed name.${NC}"
                                                        successful_installations+=("$selected_display_name (branch: $best_branch)")
                                                        app_installed=true
                                                    fi
                                                fi
                                            fi
                                            
                                            if [[ "$app_installed" == false ]]; then
                                                lowercase_name=$(echo "$selected_repo" | tr '[:upper:]' '[:lower:]')
                                                if [[ "$lowercase_name" != "$selected_repo" ]]; then
                                                    echo -e "${LIGHT_BLUE}Trying lowercase: \"$lowercase_name\"${NC}"
                                                    if bench --site "$site_name" install-app "$lowercase_name" 2>/dev/null; then
                                                        echo -e "${GREEN}✓ Successfully installed using lowercase name.${NC}"
                                                        successful_installations+=("$selected_display_name (branch: $best_branch)")
                                                        app_installed=true
                                                    fi
                                                fi
                                            fi
                                            
                                            if [[ "$app_installed" == false && -d "$app_dir" ]]; then
                                                for subdir in "$app_dir"/*/; do
                                                    if [[ -d "$subdir" && -f "$subdir/__init__.py" ]]; then
                                                        potential_app_name=$(basename "$subdir")
                                                        if [[ "$potential_app_name" != "tests" && "$potential_app_name" != "docs" && "$potential_app_name" != "__pycache__" ]]; then
                                                            echo -e "${LIGHT_BLUE}Trying directory name: \"$potential_app_name\"${NC}"
                                                            if bench --site "$site_name" install-app "$potential_app_name" 2>/dev/null; then
                                                                echo -e "${GREEN}✓ Successfully installed using directory name.${NC}"
                                                                successful_installations+=("$selected_display_name (branch: $best_branch)")
                                                                app_installed=true
                                                                break
                                                            fi
                                                        fi
                                                    fi
                                                done
                                            fi
                                            
                                            if [[ "$app_installed" == false ]]; then
                                                echo -e "${RED}✗ Failed to install \"$selected_display_name\" after trying all strategies.${NC}"
                                                echo -e "${YELLOW}This app may be incompatible with bench $bench_version or missing dependencies.${NC}"
                                                installation_errors+=("$selected_display_name (branch: $best_branch): Installation failed (compatibility/dependency issues)")
                                            fi
                                            
                                            rm -f /tmp/bench_error_$$.log
                                        else
                                            if [[ -d "apps/$selected_repo" ]]; then
                                                echo -e "${YELLOW}⚠ App was cloned but failed during pip install phase.${NC}"
                                                echo -e "${RED}✗ \"$selected_display_name\" has dependency/compatibility issues with bench $bench_version.${NC}"
                                                
                                                if [[ -f /tmp/bench_error_$$.log ]]; then
                                                    echo -e "${LIGHT_BLUE}Error details:${NC}"
                                                    tail -3 /tmp/bench_error_$$.log | grep -E "(ERROR|Failed|returned non-zero)" || echo "Check app requirements and compatibility."
                                                fi
                                                
                                                installation_errors+=("$selected_display_name (branch: $best_branch): Dependency/compatibility issues")
                                            else
                                                echo -e "${RED}✗ Failed to clone \"$selected_display_name\" from repository.${NC}"
                                                installation_errors+=("$selected_display_name (branch: $best_branch): Git clone failed")
                                            fi
                                            
                                            rm -f /tmp/bench_error_$$.log
                                        fi
                                        
                                        echo -e "\n${LIGHT_BLUE}────────────────────────────────────────${NC}\n"
                                    done

                                    echo -e "${GREEN}╔══════════════════════════════════════╗${NC}"
                                    echo -e "${GREEN}║           Installation Summary       ║${NC}"
                                    echo -e "${GREEN}╚══════════════════════════════════════╝${NC}"
                                    
                                    if [ "${#successful_installations[@]}" -gt 0 ]; then
                                        echo -e "${GREEN}✓ Successfully installed ${#successful_installations[@]} apps:${NC}"
                                        for app in "${successful_installations[@]}"; do
                                            echo -e "  ${GREEN}✓${NC} $app"
                                        done
                                        echo ""
                                    fi
                                    
                                    if [ "${#installation_errors[@]}" -gt 0 ]; then
                                        echo -e "${RED}✗ Failed to install ${#installation_errors[@]} apps:${NC}"
                                        for error in "${installation_errors[@]}"; do
                                            echo -e "  ${RED}✗${NC} $error"
                                        done
                                        echo ""
                                        echo -e "${YELLOW}Note: Some apps may not be compatible with bench $bench_version${NC}"
                                        echo -e "${YELLOW}or may require specific dependencies that are not installed.${NC}"
                                    fi

                                    rm -rf "$tmp_dir"
                                    
                                    if [ "${#successful_installations[@]}" -gt 0 ]; then
                                        echo -e "${YELLOW}Restarting services to apply changes...${NC}"
                                        sudo supervisorctl restart all 2>/dev/null || true
                                        echo -e "${GREEN}Services restarted successfully.${NC}"
                                    fi
                                    fi
                                fi
                            fi
                        fi
                    fi
                fi
                ;;
            *)
                echo -e "${RED}Skipping additional apps installation.${NC}"
                ;;
        esac

        #
        # ─── SSL SECTION ────────────────────────────────────────────────────────────────
        #
        echo -e "${YELLOW}Would you like to install SSL? (yes/no)${NC}"
        read -p "Response: " continue_ssl
        continue_ssl=$(echo "$continue_ssl" | tr '[:upper:]' '[:lower:]')

        case "$continue_ssl" in
            "yes"|"y")
                if is_ip_address "$site_name"; then
                    echo -e "${YELLOW}SSL is skipped for IP-based site names. Use a real domain if you want certbot to run.${NC}"
                    sleep 2
                else
                    echo -e "${YELLOW}Make sure your domain name points to this instance and is reachable before you proceed.${NC}"
                    sleep 3

                    if ! command -v certbot >/dev/null 2>&1; then
                        read -p "Enter your email address: " email_address

                        echo -e "${YELLOW}Installing Certbot...${NC}"
                        sleep 1
                        if [ "$DISTRO" == "Debian" ]; then
                            echo -e "${YELLOW}Fixing openssl package on Debian...${NC}"
                            sleep 4
                            sudo pip3 uninstall cryptography -y
                            yes | sudo pip3 install pyopenssl==22.0.0 cryptography==36.0.0
                            echo -e "${GREEN}Package fixed${NC}"
                            sleep 2
                        fi

                        sudo apt install snapd -y && \
                        sudo snap install core && \
                        sudo snap refresh core && \
                        sudo snap install --classic certbot && \
                        sudo ln -s /snap/bin/certbot /usr/bin/certbot

                        echo -e "${GREEN}Certbot installed successfully.${NC}"
                    else
                        echo -e "${GREEN}Certbot is already installed. Skipping installation.${NC}"
                        sleep 1
                        read -p "Enter your email address: " email_address
                    fi

                    echo -e "${YELLOW}Obtaining and installing SSL certificate...${NC}"
                    sleep 2
                    sudo certbot --nginx --non-interactive --agree-tos --email "$email_address" -d "$site_name"
                    echo -e "${GREEN}SSL certificate installed successfully.${NC}"
                    sleep 2
                fi
                ;;
            *)
                echo -e "${RED}Skipping SSL installation...${NC}"
                ;;
        esac

        if [[ -n "${VIRTUAL_ENV:-}" ]] && type deactivate &>/dev/null; then
            deactivate || true
        fi

        echo -e "${GREEN}--------------------------------------------------------------------------------"
        if [[ "${PRODUCT_STACK}" == "omnexa_free" ]]; then
            echo -e "Congratulations! You have successfully installed ErpGenex (Frappe + free Omnexa apps) on $version_choice."
            if is_ip_address "$site_name"; then
                echo -e "Open http://$server_host:8000 or the configured port-based URL to begin."
            else
                echo -e "Open https://$site_name (with SSL + FQDN) or http://$server_host to begin."
            fi
            echo -e "Product stack: Omnexa free — ${ERPGENEX_APP} product app was not installed on this site."
        else
            echo -e "Congratulations! You have successfully installed the ErpGenex stack ($version_choice)."
            if is_ip_address "$site_name"; then
                echo -e "Open http://$server_host:8000 or the configured port-based URL to begin."
            else
                echo -e "Open https://$site_name (with SSL + FQDN) or http://$server_host to begin."
            fi
            echo -e "If you installed ${ERPGENEX_APP}, it is on this site; add other apps as needed."
            echo -e "Frappe docs: https://frappeframework.com"
        fi
        echo -e "--------------------------------------------------------------------------------${NC}"
        ;;
    *)

        echo -e "${YELLOW}Getting your site ready for development...${NC}"
        sleep 2
        source ~/.profile
        if [[ "$bench_version" == "version-16" ]]; then
            nvm alias default 24
        elif [[ "$bench_version" == "version-15" ]]; then
            nvm alias default 18
        else
            nvm alias default 16
        fi
        bench use "$site_name"
        bench build
        echo -e "${GREEN}Done!${NC}"
        sleep 5

        echo -e "${GREEN}-----------------------------------------------------------------------------------------------"
        if [[ "${PRODUCT_STACK}" == "omnexa_free" ]]; then
            echo -e "Congratulations! Frappe + Omnexa free apps — $version_choice development environment."
            echo -e "Run bench start, then open http://$server_host:8000 (no ${ERPGENEX_APP} product app on site)."
        else
            echo -e "Congratulations! Frappe bench ($version_choice) — ErpGenex product stack."
            echo -e "Run bench start and open http://$server_host:8000 — see https://frappeframework.com for developer docs."
        fi
        echo -e "-----------------------------------------------------------------------------------------------${NC}"
        ;;
esac
