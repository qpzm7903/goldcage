#!/usr/bin/perl
# GoldCage 金丝笼 · 作者 jidouqie（全网同名「吉豆茄」）· github.com/jidouqie/goldcage · 禁止去除署名，见 LICENSE-KEEP-ATTRIBUTION
# 旧实例可能由旧版 Compose 文件创建。按运行中容器恢复命令、环境和单文件挂载。
use strict;
use warnings;
use JSON::PP;
use Cwd qw(abs_path);
my ($dir, $project, $desktop_image, $net_image, $proxy) = @ARGV;
my $json = JSON::PP->new->utf8;
local $/;
my $cfg = $json->decode(<STDIN>);
die "需要独立的外部 /config 卷\n" unless $cfg->{volumes}{data}{external};
delete $cfg->{services}{desktop}{build};
for my $name (qw(desktop net)) {
    my $s = $cfg->{services}{$name};
    open my $fh, '<', "$dir/$name.json" or die $!;
    my $old = $json->decode(<$fh>)->[0];
    my $c = $old->{Config};
    die "实例不匹配\n" unless $c->{Labels}{'com.docker.compose.project'} eq $project
        && $c->{Labels}{'com.docker.compose.service'} eq $name;
    $s->{image} = $name eq 'desktop' ? $desktop_image : $net_image;
    $s->{entrypoint} = $c->{Entrypoint};
    $s->{command} = $c->{Cmd};
    $s->{environment} = { map { split /=/, $_, 2 } @{$c->{Env}} };
    if ($name eq 'net') {
        die "主机名变更，请先核实\n" unless $s->{hostname} eq $c->{Hostname};
    }
    if ($name eq 'desktop') {
        die "桌面必须共享网关网络\n" unless $s->{network_mode} eq 'service:net';
        die "旧实例的内存设置不匹配\n" unless $s->{mem_limit} == $old->{HostConfig}{Memory};
    }
    my %old = map { $_->{Destination} => $_ } @{$old->{Mounts}};
    my @mounts;
    for my $v (@{$s->{volumes}}) {
        my $target = $v->{target};
        my $m = delete $old{$target};
        next if !$m && $target eq '/usr/local/bin/net-entrypoint.sh';
        die "挂载有变化 $target\n" unless $m && $v->{type} eq $m->{Type} && !$v->{read_only} == !!$m->{RW};
        if ($v->{type} eq 'volume') {
            die "卷有变化 $target\n" unless $cfg->{volumes}{$v->{source}}{name} eq $m->{Name};
        } else {
            if ($target eq '/etc/sing-box/config.json' || $target eq '/usr/local/bin/net-entrypoint.sh' || $target eq '/etc/resolv.conf') {
                die "代理路径不一致\n" if $target eq '/etc/sing-box/config.json' && abs_path($proxy) ne abs_path($v->{source});
                my $file = "$dir/$name-" . (split m{/}, $target)[-1];
                system('docker','cp',"$old->{Id}:$target",$file) == 0 or die "备份挂载失败\n";
                system('cmp','-s',$file,$proxy) == 0 or die "已挂载代理与磁盘内容不同\n" if $target eq '/etc/sing-box/config.json';
                $v->{source} = $file;
            } else {
                die "挂载路径有变化 $target\n" unless abs_path($v->{source}) eq abs_path($m->{Source});
            }
        }
        push @mounts, $v;
    }
    die "发现额外挂载，请先核实\n" if keys %old;
    $s->{volumes} = \@mounts;
    for my $value (values %{$s->{environment}}, @{$s->{entrypoint} // []}, @{$s->{command} // []}) {
        $value =~ s/\$/\$\$/g;
    }
}
print $json->encode($cfg);
