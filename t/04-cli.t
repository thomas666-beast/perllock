use strict;
use warnings;
use Test::More;
use lib 'lib';
use Cwd qw(abs_path);
use Config;
use File::Temp qw(tempdir);
use File::Path qw(make_path);
use PerlLock::Env;
use PerlLock::CLI;

my $root = abs_path(tempdir(CLEANUP => 1));
make_path("$root/sub/deeper");
open my $cf, '>', "$root/cpanfile" or die $!; close $cf;

is(PerlLock::Env->find_root("$root/sub/deeper"), $root, 'find_root from subdir');
is(PerlLock::Env->find_root($root), $root, 'find_root at root');

my $base = { PATH => '/usr/bin', PERL5LIB => '/old/lib', KEEP => 'me' };
my $env  = PerlLock::Env->env_for('/proj', env => $base);
my $sep  = $Config{path_sep};
like($env->{PERL5LIB}, qr{\A\Q/proj/local/lib/perl5/$Config{archname}\E}, 'arch dir first');
like($env->{PERL5LIB}, qr{\Q/proj/local/lib/perl5$sep/old/lib\E\z}, 'old PERL5LIB kept last');
is($env->{PATH}, "/proj/local/bin$sep/usr/bin", 'PATH prefixed');
is($env->{PERLLOCK_ROOT}, '/proj', 'root exported');
is($env->{PERLLOCK_LOCAL}, '/proj/local', 'local exported');
is($env->{KEEP}, 'me', 'other vars kept');
is($base->{PATH}, '/usr/bin', 'input env not modified');

my $e2 = PerlLock::Env->env_for('/p', env => {});
is($e2->{PATH}, '/p/local/bin', 'works with empty PATH');

sub cli {
    my (%o) = @_;
    my ($out, $err) = ('', '');
    open my $o, '>', \$out; open my $e, '>', \$err;
    my $cli = PerlLock::CLI->new(out => $o, err => $e, %o);
    return ($cli, \$out, \$err);
}

{
    my ($cli, $out) = cli();
    is($cli->run('version'), 0, 'version exit code');
    like($$out, qr/\Aperllock \d/, 'version output');
}
{
    my ($cli, undef, $err) = cli();
    is($cli->run('bogus'), 2, 'unknown command');
    like($$err, qr/unknown command 'bogus'/, 'unknown command message');
}
{
    my ($cli, undef, $err) = cli(cwd => "$root/sub");
    is($cli->run('exec', 'true'), 1, 'exec fails without local/');
    like($$err, qr/perllock install/, 'hint to install');
}
{
    make_path("$root/local");
    my @got;
    my ($cli) = cli(cwd => "$root/sub", exec => sub { @got = @_ });
    is($cli->run('exec', '--', 'perl', '-v'), 0, 'exec ok');
    is_deeply([ @got[1 .. $#got] ], ['perl', '-v'], 'command passed, -- stripped');
    is($got[0]{PERLLOCK_ROOT}, $root, 'env passed to exec');
}
{
    my ($cli, undef, $err) = cli(cwd => "$root/sub");
    is($cli->run('exec'), 1, 'exec without command');
    like($$err, qr/usage: perllock exec/, 'exec usage');
}
{
    my ($cli, undef, $err) = cli(cwd => "$root/sub");
    is($cli->run('install'), 1, 'install stub fails for now');
    like($$err, qr/not implemented/, 'install stub message');
}
{
    my $env = PerlLock::Env->env_for($root);
    local %ENV = %$env;
    open my $ph, '-|', $^X, '-e', 'print $ENV{PERLLOCK_LOCAL}' or die $!;
    my $got = <$ph>; close $ph;
    is($got, "$root/local", 'env really reaches a child process');
}

done_testing;
