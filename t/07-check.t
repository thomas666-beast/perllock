use strict;
use warnings;
use Test::More;
use lib 'lib';
use File::Temp qw(tempdir);
use File::Path qw(make_path remove_tree);
use JSON::PP ();
use PerlLock::Check;
use PerlLock::Lock;
use PerlLock::CLI;

sub spew { open my $f, '>', $_[0] or die "$_[0]: $!"; print {$f} $_[1]; close $f }

sub fixture {
    my ($root, $dist, $ver, $path, $mod) = @_;
    my $m = "$root/local/lib/perl5/x86_64-linux/.meta/$dist";
    make_path($m);
    spew("$m/install.json", JSON::PP::encode_json({
        name => $mod, version => $ver, dist => $dist, pathname => $path,
        provides => { $mod => { file => 'x.pm', version => $ver } },
    }));
}

sub base {
    my $root = tempdir(CLEANUP => 1);
    fixture($root, 'Try-Tiny-0.31', '0.31', 'E/ET/ETHER/Try-Tiny-0.31.tar.gz', 'Try::Tiny');
    PerlLock::Lock->write_lock("$root/perl.lock", PerlLock::Lock->read_installs("$root/local"));
    set_cpanfile($root, "requires 'Try::Tiny', '0.20';\nrequires 'strict';\nrequires 'perl', '5.008';\n"
                      . "on develop => sub { requires 'Dev::Only', '9'; };\n");
    return $root;
}

sub set_cpanfile { spew("$_[0]/cpanfile", $_[1]) }
sub problems { join "\n", @{ PerlLock::Check->run(root => $_[0])->{problems} } }

my $r = base();
my $res = PerlLock::Check->run(root => $r);
is_deeply($res->{problems}, [], 'clean project has no problems');
like($res->{notes}[0], qr/strict/, 'system module noted');

ok(PerlLock::Check::satisfies('0.31', '>= 0.20, < 1.0'), 'range satisfied');
ok(!PerlLock::Check::satisfies('0.31', '< 0.20'), 'range violated');
ok(PerlLock::Check::satisfies('undef', 0), 'undef satisfies 0');
ok(!eval { PerlLock::Check::satisfies('1', 'nonsense!'); 1 }, 'bad spec dies');

set_cpanfile($r, "requires 'Try::Tiny', '0.32';\n");
like(problems($r), qr/Try::Tiny 0\.32 required but perl\.lock has 0\.31 \(Try-Tiny-0\.31\)/, 'too-new requirement');

set_cpanfile($r, "requires 'Try::Tiny', '>= 0.20, < 1.0';\n");
is(problems($r), '', 'range spec ok');
set_cpanfile($r, "requires 'Try::Tiny', '< 0.20';\n");
like(problems($r), qr/Try::Tiny/, 'range spec violated');

set_cpanfile($r, "requires 'Not::There::Anywhere';\n");
like(problems($r), qr/Not::There::Anywhere is required but not in perl\.lock and not installed/, 'missing module');

set_cpanfile($r, "requires 'perl', '99';\n");
like(problems($r), qr/perl 99 required, running /, 'perl too old');

set_cpanfile($r, "requires 'Try::Tiny';\n");
fixture($r, 'Extra-1', '1', 'A/AB/ABC/Extra-1.tar.gz', 'Extra');
like(problems($r), qr/Extra-1 is installed but not in perl\.lock/, 'installed but not locked');
remove_tree("$r/local/lib/perl5/x86_64-linux/.meta/Extra-1");

remove_tree("$r/local/lib/perl5/x86_64-linux/.meta/Try-Tiny-0.31");
like(problems($r), qr/Try-Tiny-0\.31 is in perl\.lock but not installed/, 'locked but not installed');

fixture($r, 'Try-Tiny-0.31', '0.31', 'X/XX/XXX/Try-Tiny-0.31.tar.gz', 'Try::Tiny');
like(problems($r), qr/Try-Tiny-0\.31: installed X\/XX\/XXX.* but perl\.lock has E\/ET\/ETHER/, 'path mismatch');

my $bare = tempdir(CLEANUP => 1);
my $p = problems($bare);
like($p, qr/cpanfile not found/, 'no cpanfile');
like($p, qr/perl\.lock not found/, 'no lock');
like($p, qr/local\/ is missing/, 'no local');

{
    my $ok = base();
    my ($out, $err) = ('', '');
    open my $o, '>', \$out; open my $e, '>', \$err;
    my $cli = PerlLock::CLI->new(cwd => $ok, out => $o, err => $e);
    is($cli->run('check'), 0, 'CLI check ok');
    like($out, qr/perllock: ok/, 'CLI ok output');
    set_cpanfile($ok, "requires 'Try::Tiny', '9';\n");
    $out = '';
    is($cli->run('check'), 1, 'CLI check fails');
    like($out, qr/problem: Try::Tiny 9 required/, 'CLI problem output');
}

done_testing;
