#!/usr/bin/perl
# GoldCage 金丝笼 · 作者 jidouqie（全网同名「吉豆茄」）· github.com/jidouqie/goldcage · 禁止去除署名，见 LICENSE-KEEP-ATTRIBUTION
# GoldCage 启动器本地后台管理服务（macOS 原生 Perl 标准库实现，零第三方依赖）
# 仅监听 127.0.0.1，通过随机启动 Token + 无 CORS 头防御外部网页跨站请求（CSRF）。
# 全链路严格处理 UTF-8 文件系统路径（完美兼容含中文路径如「桌面」「作者版」等目录）。
use strict;
use warnings;
use utf8;
use IO::Socket::INET;
use JSON::PP qw(encode_json decode_json);
use POSIX qw(:sys_wait_h strftime);
use Cwd qw(abs_path);
use File::Basename qw(dirname);
use File::Temp qw(tempfile);

binmode(STDOUT, ':utf8');
binmode(STDERR, ':utf8');

$ENV{PATH} = "/usr/local/bin:/opt/homebrew/bin:/Applications/Docker.app/Contents/Resources/bin:/usr/bin:/bin:/usr/sbin:/sbin:" . ($ENV{PATH} // '');

# 操作系统边界 UTF-8 编解码辅助函数：内部一律使用解码后的 Unicode 字符，进出内核/Shell 一律转为 UTF-8 字节流
sub fs_bytes {
    my ($s) = @_;
    return '' unless defined $s;
    my $b = "$s";
    utf8::encode($b) if utf8::is_utf8($b);
    return $b;
}

sub dec_utf8 {
    my ($s) = @_;
    return '' unless defined $s;
    my $c = "$s";
    utf8::decode($c) unless utf8::is_utf8($c);
    return $c;
}

sub f_exists { return -f fs_bytes($_[0]); }
sub d_exists { return -d fs_bytes($_[0]); }
sub w_exists { return -w fs_bytes($_[0]); }

my $ROOT_RAW = abs_path(dirname(abs_path($0)) . '/..');
chdir($ROOT_RAW) or die "无法进入项目目录 $ROOT_RAW: $!\n";
my $ROOT = dec_utf8($ROOT_RAW);

my $REQ_PORT   = int($ENV{LAUNCHER_PORT} // 3399);
my $STATE_FILE = "$ROOT/.launcher-state";
my $TOKEN_FILE = "$ROOT/.launcher-token";
my $TASK_DIR   = "$ROOT/.launcher-tasks";
my $BUILD_REV  = 'ukjMtITMt';
mkdir(fs_bytes($TASK_DIR), 0700) unless d_exists($TASK_DIR);

# 持久化本机专属防跨站 Token（权限 0600 仅当前系统用户可读；服务重启后已打开的窗口仍无缝有效，不再报 Invalid launcher token）
my @HEX = ('0'..'9', 'a'..'f');
my $BOOT_TOKEN = '';
if (f_exists($TOKEN_FILE)) {
    if (open(my $tfh, '<:raw', fs_bytes($TOKEN_FILE))) {
        my $saved = <$tfh> // '';
        close($tfh);
        $saved =~ s/\s+//g;
        $BOOT_TOKEN = $saved if $saved =~ /^[0-9a-f]{32}$/;
    }
}
if (!$BOOT_TOKEN) {
    $BOOT_TOKEN = join('', map { $HEX[int(rand(16))] } 1..32);
    if (open(my $tfh, '>:raw', fs_bytes($TOKEN_FILE))) {
        chmod(0600, fs_bytes($TOKEN_FILE));
        print $tfh "$BOOT_TOKEN\n";
        close($tfh);
    }
}

$SIG{PIPE} = 'IGNORE';

my $server;
my $PORT = $REQ_PORT;
for (my $try = 0; $try < 40; $try++) {
    $server = IO::Socket::INET->new(
        LocalAddr => '127.0.0.1',
        LocalPort => $PORT,
        Proto     => 'tcp',
        Listen    => 32,
        ReuseAddr => 1,
    );
    last if $server;
    $PORT++;
}
die "无法在 127.0.0.1 绑定启动器端口\n" unless $server;

if (open(my $sf, '>:raw', fs_bytes($STATE_FILE))) {
    chmod(0600, fs_bytes($STATE_FILE));
    print $sf "$$:$PORT\n";
    close($sf);
}

END {
    if (defined($STATE_FILE) && f_exists($STATE_FILE)) {
        if (open(my $fh, '<:raw', fs_bytes($STATE_FILE))) {
            my $line = <$fh> // '';
            close($fh);
            unlink(fs_bytes($STATE_FILE)) if $line =~ /^$$:/;
        }
    }
}

print "GoldCage Launcher listening on http://127.0.0.1:$PORT\n";

sub read_file_utf8 {
    my ($p) = @_;
    open(my $fh, '<:raw', fs_bytes($p)) or return '';
    local $/; my $s = <$fh>; close($fh);
    return dec_utf8($s);
}

sub read_env_map {
    my ($p) = @_;
    my %m;
    return \%m unless f_exists($p);
    for my $line (split /\r?\n/, read_file_utf8($p)) {
        next if $line =~ /^\s*#/ || $line !~ /^([A-Za-z0-9_]+)=(.*)$/;
        $m{$1} = $2;
    }
    return \%m;
}

sub write_env_key {
    my ($p, $key, $val) = @_;
    $val //= '';
    $val =~ s/[\r\n]+/ /g;
    my @lines = f_exists($p) ? split(/\r?\n/, read_file_utf8($p), -1) : ();
    pop @lines if @lines && $lines[-1] eq '';
    my $done = 0;
    for my $ln (@lines) {
        if (!$done && $ln =~ /^#?\Q$key\E=/) {
            $ln = "$key=$val";
            $done = 1;
        }
    }
    push @lines, "$key=$val" unless $done;
    my $content = join("\n", @lines) . "\n";
    open(my $fh, '>:raw', fs_bytes($p)) or return 0;
    print $fh fs_bytes($content);
    close($fh);
    return 1;
}

sub mask_node_url {
    my ($u) = @_;
    return '' unless defined $u && length $u;
    if ($u =~ m{^([a-zA-Z0-9+.-]+://)([^@#\?]+)\@(.+)$}) {
        return "${1}***\@$3";
    }
    if ($u =~ m{^(vmess://)(.{10}).+$}i) {
        return "${1}${2}...";
    }
    if ($u =~ m{^(https?://[^/\?]+)(/.*)$}i) {
        return "${1}/***";
    }
    return $u;
}

sub shell_quote {
    my ($s) = @_;
    $s //= '';
    $s =~ s/'/'\\''/g;
    return "'$s'";
}

sub run_bash_capture {
    my ($script) = @_;
    my $cmd = fs_bytes("/bin/bash -c " . shell_quote($script) . " 2>&1");
    my $out = `$cmd`;
    my $rc  = ($? == -1) ? 1 : ($? >> 8);
    return ($rc, dec_utf8($out));
}

sub start_async_task {
    my ($bash_body) = @_;
    my $tid = sprintf("t_%d_%04d", time(), int(rand(10000)));
    my $log_file  = "$TASK_DIR/$tid.log";
    my $code_file = "$TASK_DIR/$tid.exit";
    if (open(my $lf, '>:raw', fs_bytes($log_file))) { close($lf); }

    my $pid = fork();
    if (defined($pid) && $pid == 0) {
        my $grand = fork();
        if (defined($grand) && $grand == 0) {
            close($server);
            open(STDIN,  '<', '/dev/null');
            open(STDOUT, '>>:raw', fs_bytes($log_file));
            open(STDERR, '>&STDOUT');
            chdir(fs_bytes($ROOT));
            my $rc = system('/bin/bash', '-c', fs_bytes($bash_body));
            my $exit_code = ($rc == -1) ? 1 : ($rc >> 8);
            if (open(my $cf, '>:raw', fs_bytes($code_file))) {
                print $cf "$exit_code\n";
                close($cf);
            }
            POSIX::_exit(0);
        }
        POSIX::_exit(0);
    }
    waitpid($pid, 0) if defined $pid;
    return $tid;
}

sub get_project_prefix {
    my $compose = read_file_utf8("$ROOT/compose.yaml");
    if ($compose =~ /^name:\s*([A-Za-z0-9_-]+)/m) {
        return $1;
    }
    return 'goldcage';
}

sub parse_singbox_summary {
    my ($sb_path) = @_;
    return ('', '', '') unless f_exists($sb_path);
    my $raw = read_file_utf8($sb_path);
    my $j = eval { decode_json(fs_bytes($raw)) };
    return ('', '', '') unless ref($j) eq 'HASH' && ref($j->{outbounds}) eq 'ARRAY' && @{ $j->{outbounds} };
    my $ob = $j->{outbounds}[0];
    my $proto = $ob->{type} // '';
    my $srv   = $ob->{server} // '';
    my $prt   = $ob->{server_port} // (ref($ob->{server_ports}) eq 'ARRAY' ? join(',', @{ $ob->{server_ports} }) : '');
    my $ep    = ($srv eq 'host.docker.internal') ? "127.0.0.1:$prt" : ($srv ? "$srv:$prt" : '');
    return ($proto, $ep, $ob->{tag} // '');
}

my %ENV_REGISTRY;

sub probe_live_container_meta {
    my ($cid) = @_;
    return ('', '', '', '', '', '') unless $cid;
    my $sh = q~
v=""; p=""; ip=""; cc=""; city=""; tz=""; lang=""
if [ -r /config/.identity ]; then
  v=$(grep -E '^VENDOR=' /config/.identity | head -n1 | cut -d= -f2- | sed 's/\\ / /g' | tr -d '"')
  p=$(grep -E '^PRODUCT=' /config/.identity | head -n1 | cut -d= -f2- | sed 's/\\ / /g' | tr -d '"')
fi
if [ -r /config/.region ]; then
  . /config/.region 2>/dev/null || true
  ip="$SAVED_IP"; cc="$SAVED_COUNTRY"; city="$SAVED_CITY"; tz="$SAVED_TZ"; lang="$SAVED_LANG"
fi
[ -z "$tz" ] && [ -r /etc/timezone ] && tz=$(cat /etc/timezone)
printf "%s|%s|%s|%s|%s|%s\n" "${v}${p:+ $p}" "$ip" "$cc" "$city" "$tz" "$lang"
~;
    my ($rc, $out) = run_bash_capture("docker exec " . shell_quote($cid) . " sh -c " . shell_quote($sh) . " 2>/dev/null");
    $out =~ s/\r?\n$//;
    my ($hw, $ip, $cc, $city, $tz, $lang) = split /\|/, ($out // ''), 6;
    $hw =~ s/\\ / /g if defined $hw;
    return ($hw // '', $ip // '', $cc // '', $city // '', $tz // '', $lang // '');
}

sub discover_docker_projects {
    my %projs;
    my ($rc, $out) = run_bash_capture(q{docker ps -a --format '{{.ID}}|{{.Names}}|{{.State}}|{{.Label "com.docker.compose.project"}}|{{.Label "com.docker.compose.service"}}|{{.Label "com.docker.compose.project.working_dir"}}'});
    return \%projs unless $rc == 0 && length $out;

    for my $ln (split /\r?\n/, $out) {
        my ($cid, $cname, $cstate, $proj, $svc, $wdir) = split /\|/, $ln, 6;
        next unless $proj && $proj =~ /^(?:goldcage|claudebox)(?:-[A-Za-z0-9_-]+)?$/;
        next unless $svc && ($svc eq 'desktop' || $svc eq 'net');
        $projs{$proj} //= { project => $proj, workdir => ($wdir // ''), running => 0 };
        $projs{$proj}{workdir} ||= $wdir if $wdir;
        if ($svc eq 'desktop') {
            $projs{$proj}{desktop_cid} = $cid;
            $projs{$proj}{running} = 1 if ($cstate // '') eq 'running';
        } elsif ($svc eq 'net') {
            $projs{$proj}{net_cid} = $cid;
        }
    }

    for my $p (keys %projs) {
        my $info = $projs{$p};
        if ($info->{net_cid}) {
            my ($nrc, $nout) = run_bash_capture("docker inspect " . shell_quote($info->{net_cid}));
            my $arr = eval { decode_json(fs_bytes($nout)) };
            if (ref($arr) eq 'ARRAY' && @$arr) {
                my $ins = $arr->[0];
                $info->{hostname} = $ins->{Config}{Hostname} // '';
                my $ports = $ins->{NetworkSettings}{Ports}{'3000/tcp'};
                if (ref($ports) eq 'ARRAY' && @$ports && $ports->[0]{HostPort}) {
                    $info->{host_port} = int($ports->[0]{HostPort});
                }
                for my $m (@{ $ins->{Mounts} // [] }) {
                    if (($m->{Destination} // '') eq '/etc/sing-box/config.json' && $m->{Source}) {
                        $info->{singbox_path} = $m->{Source};
                    }
                }
            }
        }
        if ($info->{desktop_cid}) {
            my ($drc, $dout) = run_bash_capture("docker inspect " . shell_quote($info->{desktop_cid}));
            my $arr = eval { decode_json(fs_bytes($dout)) };
            if (ref($arr) eq 'ARRAY' && @$arr) {
                my $ins = $arr->[0];
                for my $m (@{ $ins->{Mounts} // [] }) {
                    if (($m->{Destination} // '') eq '/config') {
                        $info->{data_volume} = $m->{Name} || $m->{Source} || '';
                    }
                }
                my %cenv;
                for my $e (@{ $ins->{Config}{Env} // [] }) {
                    if ($e =~ /^([A-Za-z0-9_]+)=(.*)$/) { $cenv{$1} = $2; }
                }
                $info->{cenv} = \%cenv;
            }
            if ($info->{running}) {
                my ($hw, $ip, $cc, $city, $tz, $lang) = probe_live_container_meta($info->{desktop_cid});
                $info->{hw} = $hw; $info->{live_ip} = $ip; $info->{live_cc} = $cc;
                $info->{live_city} = $city; $info->{live_tz} = $tz; $info->{live_lang} = $lang;
            }
        }
    }
    return \%projs;
}

my @SHARED_DIRS = qw(skills_dir desktop_dir downloads_dir code_dir);

sub env_settings {
    my ($env, $port) = @_;
    my $mem = 8;  # compose.yaml 的 MEM_LIMIT 默认值
    if (($env->{MEM_LIMIT} // '') =~ /\A([0-9]+)([gm])\z/i) {
        $mem = lc($2) eq 'm' ? int(($1 + 512) / 1024) : int($1);
    }
    return {
        mem_gb       => $mem,
        scale        => (($env->{BOX_SCALE} // '') eq '1' ? '1' : '2'),
        quality      => (lc($env->{BOX_FULLCOLOR} // '') eq 'true' ? 'full' : 'standard'),
        desktop_port => int($env->{DESKTOP_PORT} || $port),
        extra_ports  => ($env->{BOX_EXTRA_PORTS} // ''),
        map { $_ => ($env->{uc $_} // '') } @SHARED_DIRS,
    };
}

sub build_instance_record {
    my ($id, $nm, $proj, $wdir, $ef, $def_port_fallback, $docker_running, $dinfo, $is_ext, $disc_label) = @_;
    my $env = f_exists($ef) ? read_env_map($ef) : {};
    my $cenv = ($dinfo && $dinfo->{cenv}) ? $dinfo->{cenv} : {};

    my $prt = int($env->{DESKTOP_PORT} || ($dinfo && $dinfo->{host_port}) || $def_port_fallback);
    my $pending = read_env_map(dirname($ef) . '/.settings-pending');
    # 只看自己的容器：端口有响应可能是别的程序占着
    my $running = ($docker_running && $dinfo && $dinfo->{running}) ? 1 : 0;

    my $sb_abs = '';
    if ($env->{SINGBOX_CONFIG}) {
        my $rel = $env->{SINGBOX_CONFIG}; $rel =~ s{^\./}{};
        $sb_abs = ($rel =~ m{^/}) ? $rel : "$wdir/$rel";
    } elsif ($dinfo && $dinfo->{singbox_path}) {
        $sb_abs = $dinfo->{singbox_path};
    } else {
        $sb_abs = ($nm eq 'default' || $is_ext) ? "$wdir/proxy/sing-box.json" : "$wdir/instances/$nm/sing-box.json";
    }
    my ($ob_proto, $ob_ep) = parse_singbox_summary($sb_abs);

    my $pmode = $env->{PROXY_MODE} || '';
    if (!$pmode) {
        if ($env->{PROXY_NODE_URL}) { $pmode = 'node'; }
        elsif ($ob_proto && $ob_proto ne 'socks') { $pmode = 'node'; }
        else { $pmode = 'port'; }
    }
    my $pport = $env->{PROXY_PORT} || '';
    if (!$pport && $ob_proto eq 'socks' && $ob_ep =~ /:(\d+)$/) { $pport = $1; }
    $pport ||= ($proj =~ /^goldcage-author/ ? '3066' : '7890');

    my $node_url = $env->{PROXY_NODE_URL} // '';
    my $node_label = '';
    if ($node_url =~ /#(.+)$/) {
        $node_label = $1;
        $node_label =~ tr/+/ /;
        $node_label =~ s/%([0-9A-Fa-f]{2})/chr(hex($1))/eg;
        $node_label = dec_utf8($node_label);
    }

    my $locked_ip = $env->{BOX_LOCKED_IP} || ($dinfo && $dinfo->{live_ip}) || $cenv->{BOX_LOCKED_IP} || '';
    my $country   = $env->{BOX_COUNTRY}   || ($dinfo && $dinfo->{live_cc}) || $cenv->{BOX_COUNTRY}   || 'auto';
    $country = ($dinfo->{live_cc}) if ($country eq 'auto' && $dinfo && $dinfo->{live_cc});
    my $city      = $env->{BOX_CITY}      || ($dinfo && $dinfo->{live_city}) || $cenv->{BOX_CITY}    || '';
    my $tz        = $env->{BOX_TZ}        || ($dinfo && $dinfo->{live_tz})   || $cenv->{BOX_TZ}      || 'auto';
    $tz = ($dinfo->{live_tz}) if ($tz eq 'auto' && $dinfo && $dinfo->{live_tz});
    if (!$city && $tz && $tz ne 'auto' && $tz =~ m{/([^/]+)$}) {
        $city = $1;
        $city =~ tr/_/ /;
    }
    my $lang      = $env->{BOX_LANG}      || ($dinfo && $dinfo->{live_lang}) || $cenv->{BOX_LANG}    || 'auto';
    $lang = ($dinfo->{live_lang}) if ($lang eq 'auto' && $dinfo && $dinfo->{live_lang});
    my $hostname  = $env->{BOX_HOSTNAME}  || ($dinfo && $dinfo->{hostname})  || '';
    my $vol       = $env->{DATA_VOLUME}   || ($dinfo && $dinfo->{data_volume}) || ($nm eq 'default' ? 'desktop_config' : "desktop-${nm}_config");
    my $hw        = ($dinfo && $dinfo->{hw}) ? $dinfo->{hw} : '';
    my $disp_name = (defined($env->{BOX_DISPLAY_NAME}) && length($env->{BOX_DISPLAY_NAME})) ? $env->{BOX_DISPLAY_NAME} : $nm;

    my $inst_arg = $nm;
    if ($is_ext && $ef =~ m{/instances/([^/]+)/\.env$}) { $inst_arg = $1; }
    elsif ($is_ext) { $inst_arg = 'default'; }

    $ENV_REGISTRY{$id} = {
        id           => $id,
        name         => $nm,
        display_name => $disp_name,
        inst_arg     => $inst_arg,
        project      => $proj,
        workdir      => $wdir,
        env_file     => $ef,
        sb_path      => $sb_abs,
        desktop_port => $prt,
        is_ext       => $is_ext,
    };

    return {
        id                    => $id,
        name                  => $nm,
        display_name          => $disp_name,
        note                  => ($env->{BOX_NOTE} // ''),
        project               => $proj,
        is_external           => ($is_ext ? JSON::PP::true : JSON::PP::false),
        discovered_label      => ($disc_label // ''),
        status                => ($running ? 'running' : 'stopped'),
        desktop_port          => $prt,
        url                   => "http://127.0.0.1:$prt",
        settings              => env_settings({ %$env, %$pending }, $prt),
        settings_pending      => (keys %$pending ? JSON::PP::true : JSON::PP::false),
        proxy_mode            => $pmode,
        proxy_port            => $pport,
        proxy_node_url        => $node_url,
        proxy_node_url_masked => mask_node_url($node_url),
        proxy_sub_node        => ($env->{PROXY_SUB_NODE} // ''),
        outlet_proto          => ($ob_proto || ($pmode eq 'port' ? 'socks5' : 'node')),
        outlet_endpoint       => $ob_ep,
        outlet_label          => $node_label,
        locked_ip             => $locked_ip,
        country               => $country,
        city                  => $city,
        timezone              => $tz,
        lang                  => $lang,
        hostname              => $hostname,
        hardware_model        => $hw,
        data_volume           => $vol,
        hostrun_enabled       => (($env->{HOSTRUN_ENABLED} // '1') ne '0' ? JSON::PP::true : JSON::PP::false),
        scale                 => ($env->{BOX_SCALE} || '2'),
    };
}

# .env 不存在，或还是从模板原样复制的（LICENSE_KEY 不算），说明默认环境从没配置过
sub env_untouched {
    return 1 unless f_exists("$ROOT/.env");
    return 0 unless f_exists("$ROOT/.env.example");
    my @t = map { my $x = read_file_utf8("$ROOT/$_"); $x =~ s/^#?LICENSE_KEY=[^\n]*\n?//mg; $x =~ s/\s+\z//; $x } ('.env', '.env.example');
    return $t[0] eq $t[1] ? 1 : 0;
}

# 和 mac/lib-instance.sh 的 default_configured 同一套标准（容器由调用处判断）
sub default_configured {
    return 1 if f_exists("$ROOT/proxy/sing-box.json");
    my ($env, $tpl) = (read_env_map("$ROOT/.env"), read_env_map("$ROOT/.env.example"));
    return 1 if length($env->{PROXY_NODE_URL} // '');
    my $vol = $env->{DATA_VOLUME} // '';
    return (length($vol) && $vol ne ($tpl->{DATA_VOLUME} // '')) ? 1 : 0;
}

sub build_state {
    my ($read_only) = @_;
    my $prefix = get_project_prefix();
    my ($author_rc) = run_bash_capture("cd " . shell_quote($ROOT) . " && . mac/lib-instance.sh && is_author");
    my $is_author = ($author_rc == 0) ? JSON::PP::true : JSON::PP::false;

    if (!$read_only && !f_exists("$ROOT/.env") && f_exists("$ROOT/.env.example")) {
        run_bash_capture("cd " . shell_quote($ROOT) . " && cp .env.example .env && chmod 600 .env");
    }

    my ($d_rc, $d_out) = run_bash_capture(q{perl -e 'my $p = fork; exec @ARGV if !$p; $SIG{ALRM} = sub { kill 9, $p; exit 124 }; alarm 5; waitpid $p, 0; exit $? >> 8' docker info --format '{{.NCPU}}|{{.MemTotal}}' 2>/dev/null});
    # 限时 5 秒（写法同 lib-instance.sh 的 docker_ready）：Docker 启动过程中 docker info 可能一直不返回。没启动时也可能正常返回，内容是 0|0
    my $docker_running = ($d_rc == 0 && $d_out =~ /^[1-9]\d*\|\d+/) ? 1 : 0;
    my $docker_installed = ($docker_running || docker_installed()) ? 1 : 0;
    my ($ncpu, $mem_gb) = (0, 0);
    if ($docker_running && $d_out =~ /^(\d+)\|(\d+)/) {
        $ncpu = int($1);
        $mem_gb = int(($2 + 536870912) / 1073741824);
    }

    my $def_env = read_env_map("$ROOT/.env");
    my $def_img = $def_env->{DESKTOP_IMAGE} || ($prefix eq 'goldcage-author' ? 'goldcage-author-desktop:local' : 'goldcage-desktop:latest');
    my $image_ready = 0;
    if ($docker_running) {
        my ($irc) = run_bash_capture("docker image inspect " . shell_quote($def_img) . " >/dev/null 2>&1 || docker image inspect goldcage-author-desktop:local >/dev/null 2>&1 || docker image inspect goldcage-desktop:latest >/dev/null 2>&1");
        $image_ready = ($irc == 0) ? 1 : 0;
    }

    my $discovered = $docker_running ? discover_docker_projects() : {};
    %ENV_REGISTRY = ();
    my %seen_projects;
    my %used_volumes;

    my @local_names = ('default');
    if (opendir(my $dh, fs_bytes("$ROOT/instances"))) {
        for my $raw_d (sort readdir($dh)) {
            my $d = dec_utf8($raw_d);
            next if $d =~ /^\./;
            push @local_names, $d if f_exists("$ROOT/instances/$d/.env");
        }
        closedir($dh);
    }

    my @instances;
    my ($run_cnt, $stop_cnt) = (0, 0);
    my $def_port_fallback = ($prefix eq 'goldcage-author') ? 3317 : 3000;

    for my $nm (@local_names) {
        my $proj = ($nm eq 'default') ? $prefix : "$prefix-$nm";
        my $dinfo = $discovered->{$proj} || ($nm eq 'default' ? $discovered->{claudebox} : undef);
        $seen_projects{$proj} = 1;
        $seen_projects{claudebox} = 1 if $nm eq 'default' && $discovered->{claudebox};

        my $ef = ($nm eq 'default') ? "$ROOT/.env" : "$ROOT/instances/$nm/.env";
        my $other_real = $#local_names + scalar(grep { !$seen_projects{$_} } keys %$discovered);
        # 全新下载、还没配置过：默认环境并不存在，不显示它，让页面引导「新建环境」（点它的「启动」只会报错）
        if ($nm eq 'default' && !default_configured() && !$dinfo && ($other_real > 0 || env_untouched())) {
            next;
        }

        my $disc_lbl = $dinfo ? '已匹配本机既有环境' : '';
        my $rec = build_instance_record($nm, $nm, ($dinfo ? $dinfo->{project} : $proj), $ROOT, $ef, $def_port_fallback, $docker_running, $dinfo, 0, $disc_lbl);
        $used_volumes{$rec->{data_volume}} = 1 if $rec->{data_volume};
        push @instances, $rec;
    }

    for my $proj (sort keys %$discovered) {
        next if $seen_projects{$proj};
        my $dinfo = $discovered->{$proj};
        my $wdir = $dinfo->{workdir} || $ROOT;
        my $ef = "$wdir/.env";
        my $disp = $proj;
        if ($proj =~ /^(?:goldcage-author|goldcage|claudebox)-(.+)$/) {
            my $sub = $1;
            if (f_exists("$wdir/instances/$sub/.env")) {
                $ef = "$wdir/instances/$sub/.env";
            }
        }
        my $id = "ext:$proj";
        my $rec = build_instance_record($id, $disp, $proj, $wdir, $ef, ($proj =~ /^goldcage-author/ ? 3317 : 3000), $docker_running, $dinfo, 1, '已自动发现既有安装环境');
        $used_volumes{$rec->{data_volume}} = 1 if $rec->{data_volume};
        unshift @instances, $rec if $rec->{status} eq 'running';
        push @instances, $rec    if $rec->{status} ne 'running';
    }

    for my $it (@instances) {
        if ($it->{status} eq 'running') { $run_cnt++; } else { $stop_cnt++; }
    }

    my @orphan_vols;
    if ($docker_running) {
        my ($vrc, $vout) = run_bash_capture("docker volume ls --format '{{.Name}}' 2>/dev/null");
        if ($vrc == 0) {
            for my $v (split /\r?\n/, $vout) {
                $v =~ s/^\s+|\s+$//g;
                next unless $v =~ /^(?:claudebox-home|desktop_config|goldcage-author-home|desktop-[A-Za-z0-9_-]+_config|goldcage-author-[A-Za-z0-9_-]+_config)$/;
                next if $used_volumes{$v};
                push @orphan_vols, $v;
            }
        }
    }

    return {
        ok             => JSON::PP::true,
        os             => 'mac',
        project_prefix => $prefix,
        author_mode    => $is_author,
        docker         => {
            installed   => ($docker_installed ? JSON::PP::true : JSON::PP::false),
            starting    => ($d_rc == 124 ? JSON::PP::true : JSON::PP::false),
            running     => ($docker_running ? JSON::PP::true : JSON::PP::false),
            arch        => (`sysctl -n hw.optional.arm64 2>/dev/null` =~ /1/ ? 'arm64' : 'amd64'),
            ncpu        => $ncpu,
            mem_gb      => $mem_gb,
            image_ready => ($image_ready ? JSON::PP::true : JSON::PP::false),
        },
        summary        => {
            total   => scalar(@instances),
            running => $run_cnt,
            stopped => $stop_cnt,
        },
        orphan_volumes => \@orphan_vols,
        instances      => \@instances,
    };
}

sub resolve_target_env {
    my ($key) = @_;
    build_state() unless %ENV_REGISTRY;
    if (exists $ENV_REGISTRY{$key}) {
        return $ENV_REGISTRY{$key};
    }
    my $prefix = get_project_prefix();
    return {
        id           => $key,
        name         => $key,
        display_name => $key,
        inst_arg     => $key,
        project      => ($key eq 'default' ? $prefix : "$prefix-$key"),
        workdir      => $ROOT,
        env_file     => ($key eq 'default' ? "$ROOT/.env" : "$ROOT/instances/$key/.env"),
        desktop_port => ($prefix eq 'goldcage-author' ? 3317 : 3000),
        is_ext       => 0,
    };
}

# 挑一个不和任何安装目录、数据卷冲突的标识；Docker 没运行时查不了，返回空串
sub generate_unique_slug {
    my ($input) = @_;
    $input //= '';
    $input =~ s/^\s+|\s+$//g;
    my ($rc, $out) = run_bash_capture("cd " . shell_quote($ROOT) . " && . mac/lib-instance.sh && docker_ready && printf 'SLUG=%s\\n' \"\$(pick_instance_name " . shell_quote($input) . ")\"");
    return ($rc == 0 && $out =~ /^SLUG=([a-z0-9][a-z0-9-]*)$/m) ? $1 : '';
}

# 装了没启动和根本没装要分开提示：没装时"请先启动"会让人无从下手
sub docker_installed {
    return 1 if grep { -d $_ } ('/Applications/Docker.app', '/Applications/OrbStack.app',
        ($ENV{HOME} // '') . '/Applications/Docker.app', ($ENV{HOME} // '') . '/Applications/OrbStack.app');
    return (grep { -x "$_/docker" } split /:/, $ENV{PATH}) ? 1 : 0;
}

sub handle_start_docker {
    return { ok => JSON::PP::false, error => '还没有安装 Docker Desktop 或 OrbStack，请先下载安装' } unless docker_installed();
    my ($rc, $out) = run_bash_capture("cd " . shell_quote($ROOT) . " && . mac/lib-instance.sh && open_docker_app");
    return $rc == 0 ? { ok => JSON::PP::true } : { ok => JSON::PP::false, error => "没能打开 Docker Desktop 或 OrbStack，请从「应用程序」里手动打开：$out" };
}

sub need_docker_msg {
    return '还没有安装 Docker Desktop 或 OrbStack，请先下载安装并打开，再新建或认领环境' unless docker_installed();
    return '请先启动 Docker Desktop 或 OrbStack，再新建或认领环境（需要检查是否和已有环境冲突）';
}

sub settings_error {
    my ($msg, $errors) = @_;
    return { ok => JSON::PP::false, error => $msg, errors => ($errors // {}) };
}

sub settings_dir_error {
    my ($dir) = @_;
    return '请填写目录路径，不共享请留空' if !defined($dir) || ref($dir);
    return '' if $dir eq '';
    return '路径含有不支持的字符' if $dir =~ /[\$"'#\\`:\p{Cc}]/;
    return '请填写 /Users 或 /Volumes 下的完整路径' unless $dir =~ m{\A/(?:Users|Volumes)/.};
    return '找不到这个目录' unless d_exists($dir);
    # 符号链接和 .. 也不能指向主目录本身或允许范围之外。
    my $real = abs_path(fs_bytes($dir)) // '';
    return '目录必须位于 /Users 或 /Volumes 下' unless $real =~ m{\A/(?:Users|Volumes)/.};
    return '不能共享整个用户主目录' if $real eq (abs_path($ENV{HOME} // '') // '');
    return '';
}

sub settings_extra_ports {
    my ($value, $desktop, $errors) = @_;
    unless (encode_json($value) =~ /\A"/) {
        $errors->{extra_ports} = '请用逗号分隔端口，不需要请留空';
        return ();
    }
    $value =~ tr/，/,/;
    $value =~ s/\A +| +\z//g;
    $value =~ s/ *([,:]) */$1/g;
    $value =~ s/ +/,/g;
    my @items = split /,/, $value, -1;
    my (@ports, %seen);
    $errors->{extra_ports} = '最多添加 10 个端口' if @items > 10;
    for my $item (@items) {
        last if $errors->{extra_ports};
        unless ($item =~ /\A([0-9]{1,5})(?::([0-9]{1,5}))?\z/) {
            $errors->{extra_ports} = '请按 3777,8080:3000 的格式填写';
            last;
        }
        my ($h, $c) = (int($1), defined($2) ? int($2) : undef);
        if ($h < 1024 || $h > 65535) { $errors->{extra_ports} = '本机端口范围是 1024–65535'; }
        elsif (defined($c) && ($c < 1 || $c > 65535)) { $errors->{extra_ports} = '容器端口范围是 1–65535'; }
        elsif ($h == $desktop) { $errors->{extra_ports} = '额外端口不能与桌面端口相同'; }
        elsif ($seen{$h}++) { $errors->{extra_ports} = "本机端口 $h 重复了"; }
        else { push @ports, defined($c) ? "$h:$c" : "$h"; }
    }
    return @ports;
}

sub check_settings_ports {
    my ($target, $desktop, $extra, $errors) = @_;
    my @hosts = ($desktop, map { (split /:/)[0] } @$extra);
    my $cmd = ". mac/lib-instance.sh && instance_use " . shell_quote($target->{inst_arg})
            . " && settings_busy_ports " . join(' ', map { shell_quote($_) } @hosts);
    # 其他安装目录还可能有尚未登记到 Docker 的待生效端口。
    for my $other (values %ENV_REGISTRY) {
        next unless $other->{is_ext} && $other->{env_file} ne $target->{env_file};
        $cmd .= " && configured_ports " . shell_quote($other->{env_file});
    }
    my ($rc, $out) = run_bash_capture($cmd);
    return 0 if $rc;
    my %busy = map { $_ => 1 } split /\r?\n/, $out;
    for my $p (@hosts) {
        next unless $busy{$p};
        $errors->{$p == $desktop ? 'desktop_port' : 'extra_ports'} //= "端口 $p 已被占用，请换一个";
    }
    return 1;
}

sub stage_settings {
    my ($dir, @lines) = @_;
    my $path = fs_bytes("$dir/.settings-pending");
    return !-e $path || unlink($path) unless @lines;
    my ($fh, $tmp) = eval { tempfile('.settings-pending.XXXXXX', DIR => fs_bytes($dir)) };
    return 0 unless $fh;
    if (print($fh fs_bytes(join("\n", @lines) . "\n")) && close($fh) && rename($tmp, $path)) { return 1; }
    unlink($tmp);
    return 0;
}

sub handle_settings {
    my ($body) = @_;
    return settings_error('设置格式有误') unless ref($body) eq 'HASH';
    # 重新读取环境列表，不创建默认 .env，也不为未知名称推测路径。
    my $docker = build_state(1)->{docker};
    return settings_error('请先启动 Docker，再修改设置') unless $docker->{running};
    my $t = $ENV_REGISTRY{$body->{instance} // ''};
    return settings_error('找不到这个环境', { instance => '环境不存在' }) unless $t;
    return settings_error('不能在这里修改其他安装目录的环境', { instance => '请选择本地环境' }) if $t->{is_ext};
    return settings_error('找不到环境配置文件') unless f_exists($t->{env_file});

    my $env = read_env_map($t->{env_file});
    my $cur = env_settings($env, $t->{desktop_port});
    my ($mem, $scale, $quality, $port) = @$body{qw(mem_gb scale quality desktop_port)};
    my $max = $docker->{mem_gb};
    my %errors;
    $errors{mem_gb} = $max < 4 ? '请先把 Docker 的内存调到至少 4 GB' : "内存请填写 4 到 $max 之间的整数（GB）"
        unless encode_json($mem) =~ /\A[0-9]+\z/ && $mem >= 4 && $mem <= $max;
    $errors{scale} = '请选择 1 倍或 2 倍缩放' unless encode_json($scale) =~ /\A"[12]"\z/;
    $errors{quality} = '请选择标准或全彩画质' unless ($quality // '') =~ /\A(?:standard|full)\z/;
    $errors{desktop_port} = '桌面端口请填写 1024–65535 之间的整数'
        unless encode_json($port) =~ /\A[0-9]+\z/ && $port >= 1024 && $port <= 65535;
    my @extra = settings_extra_ports($body->{extra_ports}, $errors{desktop_port} ? 0 : $port, \%errors);
    my @dirs;
    if (($env->{HOSTRUN_ENABLED} // '1') ne '0') {
        for my $field (@SHARED_DIRS) {
            my $err = settings_dir_error($body->{$field});
            $errors{$field} = $err if $err;
        }
        if (!%errors && grep { $body->{$_} ne $cur->{$_} } @SHARED_DIRS) {
            @dirs = (map { uc($_) . "=$body->{$_}" } @SHARED_DIRS);
            push @dirs, 'BOX_DIRS_SET=1';
        }
    }
    return settings_error('请检查填写的环境设置', \%errors) if %errors;
    return settings_error('无法检查 Docker 端口，请稍后重试') unless check_settings_ports($t, $port, \@extra, \%errors);
    return settings_error('请更换被占用的端口', \%errors) if %errors;

    my @lines;
    push @lines, "MEM_LIMIT=${mem}g" if $mem != $cur->{mem_gb};
    push @lines, "BOX_SCALE=$scale" if $scale ne $cur->{scale};
    push @lines, 'BOX_FULLCOLOR=' . ($quality eq 'full' ? 'true' : 'false') if $quality ne $cur->{quality};
    push @lines, "DESKTOP_PORT=$port" if $port != $cur->{desktop_port};
    my $extra = join(',', @extra);
    push @lines, "BOX_EXTRA_PORTS=$extra" if $extra ne $cur->{extra_ports};
    stage_settings(dirname($t->{env_file}), @lines, @dirs) or return settings_error('保存设置失败，请检查目录权限');
    return { ok => JSON::PP::true };
}

sub handle_rename {
    my ($body) = @_;
    my $t    = resolve_target_env($body->{instance} // 'default');
    my $disp = $body->{display_name} // '';
    my $note = $body->{note};
    $disp =~ s/^\s+|\s+$//g;
    $disp =~ s/[\r\n]+/ /g;
    return { ok => JSON::PP::false, error => '环境显示名称不能为空' } unless length $disp;

    my $ef = $t->{env_file};
    if (!f_exists($ef) && $t->{inst_arg} eq 'default' && f_exists("$t->{workdir}/.env.example")) {
        run_bash_capture("cd " . shell_quote($t->{workdir}) . " && cp .env.example .env && chmod 600 .env");
    }
    return { ok => JSON::PP::false, error => "找不到该环境的配置文件：$ef" } unless f_exists($ef);

    write_env_key($ef, 'BOX_DISPLAY_NAME', $disp) or return { ok => JSON::PP::false, error => '写入名称失败' };
    if (defined $note) {
        $note =~ s/[\r\n]+/ /g;
        write_env_key($ef, 'BOX_NOTE', $note);
    }
    return { ok => JSON::PP::true, display_name => $disp };
}

sub handle_parse_sub {
    my ($body) = @_;
    my $url = $body->{url} // '';
    return { ok => JSON::PP::false, error => '订阅链接不能为空' } unless length $url;
    my $script = "set -e; cd " . shell_quote($ROOT) . "; . mac/lib-instance.sh; "
               . "tmp=\$(mktemp); trap 'rm -f \"\$tmp\"' EXIT; "
               . "fetch_subscription_to_file " . shell_quote($url) . " \"\$tmp\" || { echo 'FETCH_FAIL'; exit 2; }; "
               . "perl proxy/render-singbox.pl --mode node --sub-file \"\$tmp\" --list";
    my ($rc, $out) = run_bash_capture($script);
    if ($rc != 0) {
        return { ok => JSON::PP::false, error => ($out =~ /FETCH_FAIL/ ? '拉取订阅链接失败，请检查链接或网络' : "订阅解析失败：$out") };
    }
    my @nodes;
    for my $ln (split /\r?\n/, $out) {
        next unless $ln =~ /\t/;
        my ($idx, $proto, $ep, $nm) = split /\t/, $ln, 4;
        push @nodes, { index => $idx, proto => $proto, endpoint => $ep, name => ($nm // '') };
    }
    return { ok => JSON::PP::false, error => '订阅中未解析出可用节点' } unless @nodes;
    return { ok => JSON::PP::true, nodes => \@nodes };
}

sub handle_precheck {
    my ($body) = @_;
    my $mode = $body->{mode} // 'node';
    my $port = $body->{port} // '7890';
    my $nurl = $body->{node_url} // '';
    my $subn = $body->{sub_node} // '';

    my $script = "set -e; cd " . shell_quote($ROOT) . "; . mac/lib-instance.sh; "
               . "tmp_sb=\$(mktemp); trap 'stop_singbox_bridge; rm -f \"\$tmp_sb\"' EXIT; ";
    if ($mode eq 'node') {
        $script .= "render_node_url_to_singbox " . shell_quote($nurl) . " " . shell_quote($subn) . " \"\$tmp_sb\" 0 >/dev/null || { echo 'ERR:无法解析该节点或订阅链接'; exit 2; }; "
                 . "docker run --rm -i ghcr.io/sagernet/sing-box:latest check -c /dev/stdin <\"\$tmp_sb\" >/dev/null 2>&1 || { echo 'ERR:节点参数未通过 sing-box 校验'; exit 2; }; "
                 . "start_singbox_bridge \"\$tmp_sb\" || { echo 'ERR:无法启动测试容器（请确认 Docker Desktop 已运行）'; exit 2; }; "
                 . "TEST_PROXY=\"127.0.0.1:\$BRIDGE_PORT\"; SUMMARY=\"\$RENDERED_NODE_SUMMARY\"; ";
    } else {
        $script .= "ans=" . shell_quote($port) . "; ans=\"\${ans// /}\"; ans=\"\${ans#*://}\"; ans=\"\${ans%/}\"; "
                 . "if [[ \"\$ans\" =~ ^[0-9]{1,5}\$ ]]; then TEST_PROXY=\"127.0.0.1:\$ans\"; SUMMARY=\"本机端口 \$ans\"; "
                 . "elif [[ \"\$ans\" =~ ^([A-Za-z0-9.-]+):([0-9]{1,5})\$ ]]; then h=\"\${BASH_REMATCH[1]}\"; p=\"\${BASH_REMATCH[2]}\"; [ \"\$h\" = host.docker.internal ] || [ \"\$h\" = localhost ] && h=127.0.0.1; TEST_PROXY=\"\$h:\$p\"; SUMMARY=\"\$h:\$p\"; "
                 . "else echo 'ERR:端口格式无效（填如 7890 或 IP:端口）'; exit 2; fi; ";
    }
    $script .= "code=\$(curl -s -o /dev/null -m 9 -w '%{http_code}' --socks5-hostname \"\$TEST_PROXY\" https://www.gstatic.com/generate_204 2>/dev/null || true); "
             . "[ \"\$code\" = 204 ] || { echo 'ERR:隧道连接超时或端口未连通（generate_204 未返回 204）'; exit 3; }; "
             . "instance_proxy_addr() { printf '%s' \"\$TEST_PROXY\"; }; "
             . "dc() { return 1; }; "
             . "probe_proxy_geoip || { echo 'ERR:已连通但未能读取出口 GeoIP'; exit 3; }; "
             . "lang=\$(compute_english_lang \"\$PROBED_CC\" \"\$PROBED_TZ\"); "
             . "unsup=0; is_claude_unsupported_cc \"\$PROBED_CC\" && unsup=1; "
             . "cn=\$(country_cn_name \"\$PROBED_CC\"); "
             . "printf 'OK|%s|%s|%s|%s|%s|%s|%s|%s\\n' \"\$SUMMARY\" \"\$PROBED_IP\" \"\$PROBED_CC\" \"\$cn\" \"\$PROBED_CITY\" \"\$PROBED_TZ\" \"\$lang\" \"\$unsup\"";

    my ($rc, $out) = run_bash_capture($script);
    if ($out =~ /OK\|([^\n]+)/) {
        my ($sum, $ip, $cc, $cn, $city, $tz, $lang, $unsup) = split /\|/, $1, 8;
        $unsup =~ s/\s+//g if defined $unsup;
        return {
            ok               => JSON::PP::true,
            reachable        => JSON::PP::true,
            summary          => $sum,
            ip               => $ip,
            country          => $cc,
            country_cn       => $cn,
            city             => $city,
            timezone         => $tz,
            lang             => $lang,
            claude_supported => (($unsup // '0') eq '1' ? JSON::PP::false : JSON::PP::true),
        };
    }
    my $err = '节点或代理未能连通';
    if ($out =~ /ERR:([^\r\n]+)/) { $err = $1; }
    return { ok => JSON::PP::false, reachable => JSON::PP::false, error => $err };
}

sub handle_create {
    my ($body) = @_;
    my $raw_title = $body->{display_name} // $body->{name} // '';
    $raw_title =~ s/^\s+|\s+$//g;
    $raw_title =~ s/[\r\n]+/ /g;
    return { ok => JSON::PP::false, error => '请输入环境名称（支持中文或英文）' } unless length $raw_title;

    my $req_slug = $body->{slug} // $body->{name} // '';
    $req_slug =~ s/^\s+|\s+$//g;
    my $name = generate_unique_slug($req_slug);
    return { ok => JSON::PP::false, error => need_docker_msg() } unless length $name;

    my $note = $body->{note} // '';
    my $mode = $body->{mode} // 'node';
    my $port = $body->{port} // '7890';
    my $nurl = $body->{node_url} // '';
    my $subn = $body->{sub_node} // '';
    my $hr   = $body->{hostrun} ? '1' : '0';
    $note =~ s/[\r\n]+/ /g;

    my $prep = "set -e; cd " . shell_quote($ROOT) . "; . mac/lib-instance.sh; "
             . "base_sb='proxy/sing-box.json'; [ -f \"\$base_sb\" ] || base_sb='proxy/sing-box.json.example'; "
             . "dir=\"instances/$name\"; mkdir -p \"\$dir\"; "
             . "copy_instance_env \"\$dir\"; cp \"\$base_sb\" \"\$dir/sing-box.json\"; "
             . "instance_use " . shell_quote($name) . "; "
             . "dp=\$(free_port); "
             . "set_env DESKTOP_PORT \"\$dp\"; "
             . "set_env BOX_HOSTNAME \"\$(unique_hostname)\"; "
             . "set_env BOX_DISPLAY_NAME " . shell_quote($raw_title) . "; "
             . "set_env BOX_NOTE " . shell_quote($note) . "; "
             . "set_env DATA_VOLUME " . shell_quote("desktop-${name}_config") . "; "
             . "set_env SINGBOX_CONFIG " . shell_quote("./instances/$name/sing-box.json") . "; "
             . "set_env DATA_DIR ''; "
             . "set_env HOSTRUN_ENABLED '$hr'; "
             . "set_env BOX_COUNTRY auto; set_env BOX_CITY ''; set_env BOX_TZ auto; set_env BOX_LANG auto; set_env BOX_LOCKED_IP ''; ";

    if ($mode eq 'node') {
        $prep .= "set_env PROXY_MODE node; set_env PROXY_NODE_URL " . shell_quote($nurl) . "; "
               . "set_env PROXY_SUB_NODE " . shell_quote($subn) . "; set_env PROXY_URL ''; ";
    } else {
        $prep .= "set_env PROXY_MODE port; set_env PROXY_PORT " . shell_quote($port) . "; "
               . "set_env PROXY_NODE_URL ''; set_env PROXY_SUB_NODE ''; ";
    }
    # 最后立即建好数据卷占位，防止别的安装目录取到同名标识
    $prep .= "sync_outlet_from_env; docker volume create --label \"goldcage.port=\$dp\" " . shell_quote("desktop-${name}_config") . " >/dev/null";

    my ($rc, $out) = run_bash_capture($prep);
    if ($rc != 0) {
        run_bash_capture("rm -rf " . shell_quote("$ROOT/instances/$name"));
        return { ok => JSON::PP::false, error => "创建环境配置失败：$out" };
    }

    my $task_cmd = "set -e; cd " . shell_quote($ROOT) . "; "
                 . "export AUTO_DEPLOY=1 NO_BROWSER=0 GC_PANEL=1; "
                 . ". mac/lib-instance.sh; ensure_docker; start_instance " . shell_quote($name);
    my $tid = start_async_task($task_cmd);
    return { ok => JSON::PP::true, name => $name, display_name => $raw_title, task_id => $tid };
}

sub handle_adopt_volume {
    my ($body) = @_;
    my $vol       = $body->{volume} // '';
    my $raw_title = $body->{name}   // '';
    $raw_title =~ s/^\s+|\s+$//g;
    return { ok => JSON::PP::false, error => '数据卷名称无效' } unless $vol =~ /^[A-Za-z0-9_.-]+$/;
    return { ok => JSON::PP::false, error => '请输入环境名称' } unless length $raw_title;

    my ($vrc) = run_bash_capture("docker volume inspect " . shell_quote($vol) . " >/dev/null 2>&1");
    return { ok => JSON::PP::false, error => "找不到数据卷 $vol" } unless $vrc == 0;
    # 同一数据卷不能给两套环境用：可能是停着的容器，也可能只写在本目录某套配置里
    my ($urc, $uout) = run_bash_capture("cd " . shell_quote($ROOT) . "; docker ps -aq --filter " . shell_quote("volume=$vol") . "; grep -lxF " . shell_quote("DATA_VOLUME=$vol") . " .env instances/*/.env 2>/dev/null");
    return { ok => JSON::PP::false, error => "数据卷 $vol 已被另一套环境使用，不能重复认领" } if $uout =~ /\S/;

    my ($mrc, $mout) = run_bash_capture(
        "docker run --rm -v " . shell_quote("$vol:/cfg:ro") . " --entrypoint sh ghcr.io/sagernet/sing-box:latest -c "
        . shell_quote('[ -r /cfg/.region ] && . /cfg/.region; printf "%s|%s|%s|%s|%s\n" "$SAVED_COUNTRY" "$SAVED_CITY" "$SAVED_TZ" "$SAVED_LANG" "$SAVED_IP"')
    );
    $mout =~ s/\r?\n$//;
    my ($scc, $scity, $stz, $slang, $sip) = split /\|/, ($mout // ''), 5;

    if ($raw_title eq 'default') {
        my $cmd = "set -e; cd " . shell_quote($ROOT) . "; . mac/lib-instance.sh; "
                . "[ -f .env ] || { cp .env.example .env && chmod 600 .env; }; "
                . "ENV_FILE=.env; set_env DATA_VOLUME " . shell_quote($vol) . "; set_env DATA_DIR ''; "
                . ($scc   ? "set_env BOX_COUNTRY "   . shell_quote($scc)   . "; " : "")
                . ($scity ? "set_env BOX_CITY "      . shell_quote($scity) . "; " : "")
                . ($stz   ? "set_env BOX_TZ "        . shell_quote($stz)   . "; " : "")
                . ($slang ? "set_env BOX_LANG "      . shell_quote($slang) . "; " : "")
                . ($sip   ? "set_env BOX_LOCKED_IP " . shell_quote($sip)   . "; " : "")
                . "set_env BOX_NOTE " . shell_quote("认领自历史数据卷 $vol");
        my ($rc, $out) = run_bash_capture($cmd);
        return $rc == 0 ? { ok => JSON::PP::true } : { ok => JSON::PP::false, error => $out };
    }

    my $slug = generate_unique_slug($raw_title);
    return { ok => JSON::PP::false, error => need_docker_msg() } unless length $slug;
    my $prep = "set -e; cd " . shell_quote($ROOT) . "; . mac/lib-instance.sh; "
             . "base_sb='proxy/sing-box.json'; [ -f \"\$base_sb\" ] || base_sb='proxy/sing-box.json.example'; "
             . "dir=\"instances/$slug\"; mkdir -p \"\$dir\"; "
             . "copy_instance_env \"\$dir\"; cp \"\$base_sb\" \"\$dir/sing-box.json\"; "
             . "instance_use " . shell_quote($slug) . "; "
             . "dp=\$(free_port); set_env DESKTOP_PORT \"\$dp\"; "
             . "set_env BOX_HOSTNAME \"\$(unique_hostname)\"; "
             . "set_env BOX_DISPLAY_NAME " . shell_quote($raw_title) . "; "
             . "set_env DATA_VOLUME " . shell_quote($vol) . "; "
             . "set_env SINGBOX_CONFIG " . shell_quote("./instances/$slug/sing-box.json") . "; "
             . "set_env DATA_DIR ''; "
             . "set_env BOX_NOTE " . shell_quote("认领自历史数据卷 $vol") . "; "
             . "set_env BOX_COUNTRY "   . shell_quote($scc   || 'auto') . "; "
             . "set_env BOX_CITY "      . shell_quote($scity || '')     . "; "
             . "set_env BOX_TZ "        . shell_quote($stz   || 'auto') . "; "
             . "set_env BOX_LANG "      . shell_quote($slang || 'auto') . "; "
             . "set_env BOX_LOCKED_IP " . shell_quote($sip   || '');
    my ($rc, $out) = run_bash_capture($prep);
    return $rc == 0 ? { ok => JSON::PP::true } : { ok => JSON::PP::false, error => $out };
}

sub handle_update_outlet {
    my ($body) = @_;
    my $t    = resolve_target_env($body->{instance} // 'default');
    my $wdir = f_exists("$t->{workdir}/mac/lib-instance.sh") ? $t->{workdir} : $ROOT;
    my $inst = $t->{inst_arg};
    my $disp = $body->{display_name};
    my $note = $body->{note} // '';
    my $mode = $body->{mode} // 'node';
    my $port = $body->{port} // '7890';
    my $nurl = $body->{node_url} // '';
    my $subn = $body->{sub_node} // '';
    $note =~ s/[\r\n]+/ /g;

    my $upd = "set -e; cd " . shell_quote($wdir) . "; . mac/lib-instance.sh; "
            . "if [ " . shell_quote($inst) . " = default ] && [ ! -f .env ] && [ -f .env.example ]; then cp .env.example .env; chmod 600 .env; fi; "
            . "instance_use " . shell_quote($inst) . "; "
            . "PROJECT=" . shell_quote($t->{project}) . "; "
            . "old_spec=\"\$(current_proxy_env_spec)\"; "
            . "set_env BOX_NOTE " . shell_quote($note) . "; ";
    if (defined($disp) && length($disp)) {
        $disp =~ s/[\r\n]+/ /g;
        $upd .= "set_env BOX_DISPLAY_NAME " . shell_quote($disp) . "; ";
    }
    if ($mode eq 'node') {
        $upd .= "set_env PROXY_MODE node; set_env PROXY_NODE_URL " . shell_quote($nurl) . "; set_env PROXY_SUB_NODE " . shell_quote($subn) . "; set_env PROXY_URL ''; ";
    } else {
        $upd .= "set_env PROXY_MODE port; set_env PROXY_PORT " . shell_quote($port) . "; set_env PROXY_NODE_URL ''; set_env PROXY_SUB_NODE ''; ";
    }
    $upd .= "rm -f \"\$(instance_proxy_applied_file)\"; sync_outlet_from_env; "
          . "if [ -n \"\$(dc ps -q net 2>/dev/null)\" ]; then "
          . "  if probe_proxy_geoip && ! is_claude_unsupported_cc \"\$PROBED_CC\"; then "
          . "    cur_tz=\$(get_env BOX_TZ); "
          . "    if [ -n \"\$cur_tz\" ] && [ \"\$cur_tz\" != auto ]; then set_env BOX_LOCKED_IP \"\$PROBED_IP\"; fi; "
          . "  fi; "
          # 停着的环境换了出口：旧 IP 不再作数，下次启动按新出口重新锁定（地区和原来不一致时仍会先询问）
          . "elif [ \"\$(current_proxy_env_spec)\" != \"\$old_spec\" ]; then set_env BOX_LOCKED_IP ''; "
          . "fi";

    my ($rc, $out) = run_bash_capture($upd);
    if ($rc != 0) {
        return { ok => JSON::PP::false, error => "更新网络出口失败：$out" };
    }
    return { ok => JSON::PP::true, message => $out };
}

sub port_answers {
    my ($p) = @_;
    return system("curl -s -o /dev/null -m 2 http://127.0.0.1:" . int($p)) == 0;
}
sub handle_action {
    my ($body) = @_;
    my $t    = resolve_target_env($body->{instance} // 'default');
    my $wdir = f_exists("$t->{workdir}/mac/lib-instance.sh") ? $t->{workdir} : $ROOT;
    my $inst = $t->{inst_arg};
    my $proj = $t->{project};
    my $dprt = $t->{desktop_port} || ($proj =~ /^goldcage-author/ ? 3317 : 3000);
    my $act  = $body->{action} // '';

    if ($act eq 'start' || $act eq 'restart') {
        # 重启 = 先停止再走一遍启动流程（会重新核验出口 IP），已打开的桌面窗口直接刷新，不再多开一个
        my $stop = $act eq 'restart'
            ? "echo '正在停止...'; ( instance_use " . shell_quote($inst) . "; PROJECT=" . shell_quote($proj) . "; dc stop ); export GC_REUSE_WINDOW=1; " : '';
        # 用户在弹窗里确认接受的新出口 IP
        my $accept = ($body->{accept_ip} // '') =~ /^([0-9A-Fa-f.:]+)$/ ? $1 : '';
        my $task_cmd = "set -e; cd " . shell_quote($wdir) . "; "
                     . "export AUTO_DEPLOY=1 NO_BROWSER=0 GC_PANEL=1 GC_ACCEPT_IP=" . shell_quote($accept) . "; "
                     . ". mac/lib-instance.sh; "
                     # 其他目录的环境用它自己的（可能是旧的）脚本启动，别让它把本机的 GoldCage 应用改成指向那个目录
                     . ($t->{is_ext} ? "install_goldcage_app() { :; }; " : '')
                     . "ensure_docker; " . $stop
                     . "if [ " . shell_quote($inst) . " = default ] && [ ! -f proxy/sing-box.json ]; then sync_outlet_from_env; fi; "
                     # 开窗口和程序坞图标统一用启动器自带的函数，旧环境自己的脚本会重复开窗
                     . "open_desktop() { GC_PORT=\$1; }; GC_PORT=''; "
                     . "start_instance " . shell_quote($inst) . "; "
                     . "if [ -n \"\$GC_PORT\" ]; then cd " . shell_quote($ROOT) . "; . mac/lib-instance.sh; open_desktop \"\$GC_PORT\"; "
                     . "show_desktop_app " . shell_quote($t->{id}) . " " . shell_quote($t->{display_name} // $inst) . "; fi";
        my $tid = start_async_task($task_cmd);
        return { ok => JSON::PP::true, task_id => $tid };
    }

    if ($act eq 'stop') {
        my ($rc, $out) = run_bash_capture("cd " . shell_quote($wdir) . " && . mac/lib-instance.sh && instance_use " . shell_quote($inst) . " && PROJECT=" . shell_quote($proj) . " && dc stop");
        run_bash_capture("cd " . shell_quote($ROOT) . " && . mac/lib-instance.sh && remove_desktop_app " . shell_quote($t->{id}) . " keep") if $rc == 0;
        return $rc == 0 ? { ok => JSON::PP::true } : { ok => JSON::PP::false, error => $out };
    }

    # open-check：仅做出口 IP 与地区安全核验并返回桌面 URL，通过后前端再调 open-window 打开独立应用窗口
    if ($act eq 'open') {
        # 核验一律用启动器自带的函数库：跨目录接入的老版本没有 probe_proxy_geoip，用它自己的库会每次都误报探测失败
        my $chk = "set -e; cd " . shell_quote($ROOT) . "; . mac/lib-instance.sh; cd " . shell_quote($wdir) . "; "
                . "instance_use " . shell_quote($inst) . "; PROJECT=" . shell_quote($proj) . "; "
                . "port=\$(get_env DESKTOP_PORT); port=\${port:-$dprt}; "
                . "locked=\$(get_env BOX_LOCKED_IP); "
                . "if probe_proxy_geoip; then "
                . "  unsup=0; is_claude_unsupported_cc \"\$PROBED_CC\" && unsup=1; "
                . "  printf 'GEO|%s|%s|%s|%s|%s|%s|%s\\n' \"\$port\" \"\$locked\" \"\$PROBED_IP\" \"\$PROBED_CC\" \"\$PROBED_CITY\" \"\$PROBED_TZ\" \"\$unsup\"; "
                . "else printf 'NOGEO|%s|%s\\n' \"\$port\" \"\$locked\"; fi";
        my ($rc, $out) = run_bash_capture($chk);
        # 必须锚定行首：否则 NOGEO（探测失败）会被当成 GEO 误判为核验通过
        if ($out =~ /^GEO\|([^\n]+)/m) {
            my ($prt, $locked, $ip, $cc, $city, $tz, $unsup) = split /\|/, $1, 7;
            $unsup =~ s/\s+//g if defined $unsup;
            if (($unsup // '0') eq '1') {
                return {
                    ok => JSON::PP::true, blocked => JSON::PP::true, reason => 'unsupported_region',
                    url => "http://127.0.0.1:$prt",
                    locked_ip => $locked, current_ip => $ip, current_country => $cc, current_city => $city, current_tz => $tz,
                };
            }
            if (length($locked) && length($ip) && $ip ne $locked) {
                return {
                    ok => JSON::PP::true, blocked => JSON::PP::true, reason => 'ip_changed',
                    url => "http://127.0.0.1:$prt",
                    locked_ip => $locked, current_ip => $ip, current_country => $cc, current_city => $city, current_tz => $tz,
                };
            }
            return { ok => JSON::PP::true, opened => JSON::PP::true, url => "http://127.0.0.1:$prt" };
        }
        if ($out =~ /^NOGEO\|(\d+)\|([^\r\n]*)/m) {
            my ($prt, $locked) = ($1, $2);
            return {
                ok => JSON::PP::true, blocked => JSON::PP::true, reason => 'probe_failed',
                url => "http://127.0.0.1:$prt",
                locked_ip => $locked, current_ip => '', current_country => '', current_city => '', current_tz => '',
            };
        }
        return { ok => JSON::PP::false, error => "校验出口状态失败：$out" };
    }

    if ($act eq 'accept-ip-and-open') {
        my $nip = $body->{new_ip} // '';
        my $ncc = $body->{country} // '';
        my $cmd = "set -e; cd " . shell_quote($wdir) . "; . mac/lib-instance.sh; instance_use " . shell_quote($inst) . "; "
                . "port=\$(get_env DESKTOP_PORT); port=\${port:-$dprt}; "
                . "if [ -n " . shell_quote($nip) . " ] && ! is_claude_unsupported_cc " . shell_quote($ncc) . "; then set_env BOX_LOCKED_IP " . shell_quote($nip) . "; fi; "
                . "printf 'PORT|%s\\n' \"\$port\"";
        my ($rc, $out) = run_bash_capture($cmd);
        my $prt = ($out =~ /PORT\|(\d+)/) ? $1 : $dprt;
        return { ok => JSON::PP::true, opened => JSON::PP::true, url => "http://127.0.0.1:$prt" };
    }

    # 用独立应用窗口打开桌面（无标签栏和地址栏）；网页自己弹出的窗口总会带一条地址栏。出口核验由前端先调 open 完成
    if ($act eq 'open-window' || $act eq 'focus-window') {
        my $cmd = "cd " . shell_quote($wdir) . " && . mac/lib-instance.sh && instance_use " . shell_quote($inst) . " && "
                . "port=\$(get_env DESKTOP_PORT) && printf 'PORT|%s\\n' \"\${port:-$dprt}\"";
        my ($rc, $out) = run_bash_capture($cmd);
        my $prt = ($out =~ /^PORT\|(\d+)/m) ? $1 : $dprt;
        my $url = "http://127.0.0.1:$prt";
        if (!port_answers($prt)) {
            return { ok => JSON::PP::false, error => '桌面没有在运行，请先启动' };
        }
        if ($act eq 'focus-window') {
            my ($frc) = run_bash_capture("cd " . shell_quote($ROOT) . " && . mac/lib-instance.sh && focus_chrome_window $url");
            return { ok => JSON::PP::true, launched => $frc == 0 ? JSON::PP::true : JSON::PP::false };
        }
        ($rc, $out) = run_bash_capture("cd " . shell_quote($ROOT) . " && . mac/lib-instance.sh && NO_BROWSER=0 open_desktop $prt && show_desktop_app " . shell_quote($t->{id}) . " " . shell_quote($t->{display_name} // $inst));
        return { ok => JSON::PP::false, error => "打开桌面窗口失败：$out" } if $rc != 0;
        return { ok => JSON::PP::true, launched => JSON::PP::true };
    }

    if ($act eq 'claude-terminal') {
        # 生成一次性可执行 .command 跳板脚本并用 macOS 原生 open 打开 Terminal.app（无需 Automation AppleEvents 弹窗授权也能 100% 唤起终端！）
        my $launcher_cmd = "$TASK_DIR/open-claude-$inst.command";
        my $content = "#!/bin/bash\n"
                    . "cd " . shell_quote($wdir) . " || exit 1\n"
                    . "exec ./mac/claude.command --instance " . shell_quote($inst) . "\n";
        if (open(my $cfh, '>:raw', fs_bytes($launcher_cmd))) {
            print $cfh fs_bytes($content);
            close($cfh);
            chmod(0755, fs_bytes($launcher_cmd));
        }
        my ($rc, $out) = run_bash_capture("open -a Terminal " . shell_quote($launcher_cmd));
        return $rc == 0 ? { ok => JSON::PP::true } : { ok => JSON::PP::false, error => $out };
    }

    if ($act eq 'box-check') {
        my ($rc, $out) = run_bash_capture("docker compose -p " . shell_quote($proj) . " --env-file " . shell_quote($t->{env_file}) . " -f " . shell_quote("$wdir/compose.yaml") . " exec -T -u root desktop /usr/local/bin/box-check");
        return $rc == 0 ? { ok => JSON::PP::true, output => $out } : { ok => JSON::PP::false, error => $out };
    }

    if ($act eq 'delete') {
        return { ok => JSON::PP::false, error => '其他安装目录的环境不支持在此直接删除' } if $t->{is_ext};
        return { ok => JSON::PP::false, error => '环境名校验不一致' } if ($body->{confirm_name} // '') ne $inst;
        my $del = "set -e; cd " . shell_quote($wdir) . "; . mac/lib-instance.sh; instance_use " . shell_quote($inst) . "; PROJECT=" . shell_quote($proj) . "; "
                . "docker_ready || { echo '请先启动 Docker，再删除环境'; exit 1; }; "
                . "vol=\$(get_env DATA_VOLUME); dc down >/dev/null 2>&1 || true; "
                # 容器或数据卷没删掉时不能删配置，否则剩下的东西就没有入口可管了
                . "[ -z \"\$(docker ps -aq --filter label=com.docker.compose.project=\$PROJECT)\" ] || { echo '容器没有关闭成功，环境没有删除，请重试'; exit 1; }; "
                . "if [ -n \"\$vol\" ] && docker volume inspect \"\$vol\" >/dev/null 2>&1; then docker volume rm \"\$vol\" >/dev/null || { echo '数据卷正在被占用，环境没有删除'; exit 1; }; fi; "
                . ($inst eq 'default'
                    # 默认环境的配置在项目根目录：恢复成没配置过的样子，只保留 LICENSE_KEY
                    ? "key=\$(get_env LICENSE_KEY); rm -f .env proxy/sing-box.json proxy/.proxy-applied .settings-pending .settings-old compose.ports.yaml; "
                      . "if [ -n \"\$key\" ]; then cp .env.example .env; chmod 600 .env; set_env LICENSE_KEY \"\$key\"; fi"
                    : "rm -rf " . shell_quote("$wdir/instances/$inst"));
        my ($rc, $out) = run_bash_capture($del);
        run_bash_capture("cd " . shell_quote($ROOT) . " && . mac/lib-instance.sh && remove_desktop_app " . shell_quote($t->{id})) if $rc == 0;
        return $rc == 0 ? { ok => JSON::PP::true } : { ok => JSON::PP::false, error => $out };
    }

    return { ok => JSON::PP::false, error => "未知操作: $act" };
}

sub handle_task_status {
    my ($qs) = @_;
    my ($tid) = ($qs =~ /(?:^|&)id=([a-zA-Z0-9_]+)/);
    return { ok => JSON::PP::false, error => '缺少任务 id' } unless $tid;
    my $log_file  = "$TASK_DIR/$tid.log";
    my $code_file = "$TASK_DIR/$tid.exit";
    return { ok => JSON::PP::false, error => '任务不存在' } unless f_exists($log_file);
    my $log = read_file_utf8($log_file);
    if (f_exists($code_file)) {
        my $ec = int(read_file_utf8($code_file) || 0);
        return { ok => JSON::PP::true, running => JSON::PP::false, exit_code => $ec, log => $log };
    }
    return { ok => JSON::PP::true, running => JSON::PP::true, exit_code => 0, log => $log };
}

sub send_http {
    my ($client, $status, $ctype, $bytes) = @_;
    my $len = length($bytes);
    my $hdr = "HTTP/1.1 $status\r\n"
            . "Content-Type: $ctype\r\n"
            . "Content-Length: $len\r\n"
            . "Cache-Control: no-store\r\n"
            . "X-Content-Type-Options: nosniff\r\n"
            . "Connection: close\r\n\r\n";
    print $client $hdr, $bytes;
}

sub send_json {
    my ($client, $code, $obj) = @_;
    my $b = JSON::PP->new->utf8->encode($obj);
    send_http($client, $code, 'application/json; charset=utf-8', $b);
}

while (my $client = $server->accept()) {
    eval {
        $client->autoflush(1);
        my $req_line = <$client>;
        return unless defined $req_line && $req_line =~ /^([A-Z]+)\s+(\S+)\s+HTTP\//;
        my ($method, $target) = ($1, $2);
        my ($path, $qs) = split /\?/, $target, 2;
        $qs //= '';

        my %headers;
        while (my $hline = <$client>) {
            $hline =~ s/\r?\n$//;
            last if $hline eq '';
            if ($hline =~ /^([^:]+):\s*(.*)$/) {
                $headers{lc($1)} = $2;
            }
        }

        my $body_raw = '';
        my $clen = int($headers{'content-length'} // 0);
        if ($clen > 0 && $clen < 1048576) {
            my $rem = $clen;
            while ($rem > 0) {
                my $chunk = '';
                my $n = read($client, $chunk, $rem);
                last unless $n;
                $body_raw .= $chunk;
                $rem -= $n;
            }
        }

        if ($method eq 'GET' && $path eq '/api/ping') {
            send_json($client, '200 OK', { ok => JSON::PP::true, pid => $$ });
            return;
        }

        if ($method eq 'GET' && ($path eq '/' || $path eq '/index.html')) {
            my $html = read_file_utf8("$ROOT/launcher/ui/index.html");
            my $inject = qq{<script>window.__GC_TOKEN__="$BOOT_TOKEN";</script>};
            $html =~ s#<head>#<head>$inject#;
            send_http($client, '200 OK', 'text/html; charset=utf-8', fs_bytes($html));
            return;
        }

        my $tok = $headers{'x-goldcage-token'} // '';
        if ($tok ne $BOOT_TOKEN) {
            send_json($client, '403 Forbidden', { ok => JSON::PP::false, error => 'Invalid launcher token' });
            return;
        }

        if ($method eq 'GET' && $path eq '/api/state') {
            send_json($client, '200 OK', build_state());
            return;
        }
        if ($method eq 'GET' && $path eq '/api/task') {
            send_json($client, '200 OK', handle_task_status($qs));
            return;
        }

        if ($method eq 'POST') {
            my $jbody = {};
            if (length $body_raw) {
                $jbody = eval { decode_json($body_raw) } // {};
            }
            if ($path eq '/api/rename')        { send_json($client, '200 OK', handle_rename($jbody)); return; }
            if ($path eq '/api/settings')      { send_json($client, '200 OK', handle_settings($jbody)); return; }
            if ($path eq '/api/parse-sub')     { send_json($client, '200 OK', handle_parse_sub($jbody)); return; }
            if ($path eq '/api/precheck')      { send_json($client, '200 OK', handle_precheck($jbody)); return; }
            if ($path eq '/api/start-docker')  { send_json($client, '200 OK', handle_start_docker()); return; }
            if ($path eq '/api/create')        { send_json($client, '200 OK', handle_create($jbody)); return; }
            if ($path eq '/api/adopt-volume')  { send_json($client, '200 OK', handle_adopt_volume($jbody)); return; }
            if ($path eq '/api/update-outlet') { send_json($client, '200 OK', handle_update_outlet($jbody)); return; }
            if ($path eq '/api/action')        { send_json($client, '200 OK', handle_action($jbody)); return; }
        }

        send_json($client, '404 Not Found', { ok => JSON::PP::false, error => 'Not found' });
    };
    close($client);
}
