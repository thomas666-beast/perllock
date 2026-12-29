use strict;
use warnings;
use Test::More;
use lib 'lib';
use File::Temp qw(tempdir);
use File::Path qw(make_path);
use JSON::PP ();
use PerlLock;
use PerlLock::Lock;
use PerlLock::Check;
use PerlLock::CLI;

sub spew { open my $f, '>', $_[0] or die "$_[0]: $!"; print {$f} $_[1]; close $f }

sub runner {
    my ($calls) = @_;
    return sub {
        my @c = @_;
        push @$calls, \@c;
        my ($i) = grep { $c[$_] eq '-L' } 0 .. $#c;
        my $dir = $c[$i + 1];
        for my $t (@c[ $i + 2 .. $#c ]) {
            my ($mod, $ver) = split /@/, $t;
            $ver = '9.0' unless defined $ver;
            (my $dist = $mod) =~ s/::/-/g;
            $dist .= "-$ver";
            my $meta = "$dir/lib/perl5/x86_64-linux/.meta/$dist";
            make_path($meta);
            spew("$meta/install.json", JSON::PP::encode_json({
                name => $mod, version => $ver, dist => $dist,
                pathname => "A/AB/ABC/$dist.tar.gz",
                provides => { $mod => { file => 'x.pm', version => $ver } },
            }));
        }
        return 0;
    };
}

sub project {
    my ($cpanfile) = @_;
    my $root = tempdir(CLEANUP => 1);
    spew("$root/cpanfile", $cpanfile) if defined $cpanfile;
    return $root;
}

my $CF = "requires 'Try::Tiny', '0.20';\non test => sub { requires 'Test::Deep'; };\n"
       . "on develop => sub { requires 'Dev::Only'; };\n";

{
    my $p = project($CF);
    my @calls;
    PerlLock->new(root => $p, runner => runner(\@calls))->install;
    my @t = @{ $calls[0] }[ 4 .. $#{ $calls[0] } ];
    is_deeply([ sort @t ], [ 'Test::Deep', 'Try::Tiny' ], 'default phases: runtime and test, no develop');
    is_deeply(PerlLock::Lock->read_phases("$p/perl.lock"), [qw(build configure runtime test)], 'phases stored in lock');
}

{
    my $p = project($CF);
    my @calls;
    PerlLock->new(root => $p, runner => runner(\@calls))->install(without => ['test']);
    my @t = @{ $calls[0] }[ 4 .. $#{ $calls[0] } ];
    is_deeply(\@t, ['Try::Tiny'], 'without test skips test deps');
    is_deeply(PerlLock::Lock->read_phases("$p/perl.lock"), [qw(build configure runtime)], 'lock records reduced phases');
    is_deeply(PerlLock::Check->run(root => $p)->{problems}, [], 'check respects locked phases');

    ok(!eval { PerlLock->new(root => $p, runner => runner([]))->install(without => ['test']); 1 }, '--without with existing lock refused');
    like($@, qr/perl\.lock/, 'refusal mentions perl.lock');
    PerlLock->new(root => $p, runner => runner([]))->install(update => 1, without => ['test', 'develop']);
    pass('--update plus --without works');
}

{
    my $p = project($CF);
    ok(!eval { PerlLock->new(root => $p, runner => runner([]))->install(without => ['bogus']); 1 }, 'unknown phase dies');
    like($@, qr/unknown phase 'bogus'/, 'unknown phase message');
}

{
    my $p = project("requires 'Try::Tiny', '== 0.31';\n");
    my @calls;
    PerlLock->new(root => $p, runner => runner(\@calls))->install;
    is($calls[0][4], 'Try::Tiny@0.31', 'exact version becomes Module@version');
}

{
    my $p = project("requires 'Try::Tiny', '< 1.0';\n");
    ok(!eval { PerlLock->new(root => $p, runner => runner([]))->install; 1 }, 'violated upper bound aborts');
    like($@, qr/requirements not satisfied after install/, 'abort message');
    ok(!-e "$p/local", 'no local/ created on violation');
    ok(!-e "$p/local.tmp", 'tmp removed on violation');
    ok(!-e "$p/perl.lock", 'no lock written on violation');
}

{
    my $p = project($CF);
    my ($out, $err) = ('', '');
    open my $o, '>', \$out; open my $e, '>', \$err;
    my @calls;
    my $cli = PerlLock::CLI->new(cwd => $p, out => $o, err => $e, runner => runner(\@calls));
    is($cli->run('install', '--without', 'test,develop'), 0, 'CLI --without ok');
    is_deeply([ @{ $calls[0] }[ 4 .. $#{ $calls[0] } ] ], ['Try::Tiny'], 'CLI passes phases through');
    is($cli->run('install', '--bogus'), 1, 'CLI rejects unknown option');
}

done_testing;
