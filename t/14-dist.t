use strict;
use warnings;
use Test::More;
use lib 'lib';
use Archive::Tar;
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use JSON::PP ();
use PerlLock::Dist;
use PerlLock::Env;
use PerlLock::CLI;

sub spew {
    my ($path, $text) = @_;
    my ($dir) = $path =~ m{\A(.*)/[^/]+\z};
    make_path($dir) if defined $dir && !-d $dir;
    open my $f, '>', $path or die "$path: $!";
    print {$f} $text;
    close $f;
}
sub slurp { open my $f, '<', $_[0] or die "$_[0]: $!"; local $/; <$f> }

my $FOO = "package Foo;\nuse strict;\nour \$VERSION = '1.23';\n1;\n\n=head1 NAME\n\nFoo - frobnicates things\n\n=cut\n";

my $p = tempdir(CLEANUP => 1);
spew("$p/lib/Foo.pm", $FOO);
spew("$p/lib/Foo/Bar.pm", "package Foo::Bar;\n1;\n");
spew("$p/lib/.hidden", "secret\n");
spew("$p/bin/foo-tool", "#!/usr/bin/perl\nprint 1;\n");
spew("$p/t/00-load.t", "use Test::More tests => 1; ok(1);\n");
spew("$p/Changes", "Revision history\n");
spew("$p/README", "readme\n");
spew("$p/tools/release", "not shipped\n");
spew("$p/cpanfile", <<'CF');
requires 'perl', '5.010';
requires 'JSON::PP', '2.0';
requires 'Cmp::Range', '>= 1.5, < 2';
recommends 'Foo::Rec';
on test => sub { requires 'Test::Deep'; };
on develop => sub { requires 'Dev::Tool', '1'; };
CF

my $two = tempdir(CLEANUP => 1);
spew("$two/lib/A.pm", "package A; 1;\n");
spew("$two/lib/B.pm", "package B; 1;\n");
ok(!eval { PerlLock::Dist->init($two); 1 }, 'init cannot guess with two modules');
like($@, qr/cannot guess/, 'guess message');

my $cfg = PerlLock::Dist->init($p);
is($cfg->{name}, 'Foo', 'init guesses the main module');
is_deeply($cfg->{exe_files}, ['bin/foo-tool'], 'init finds scripts');
ok(!eval { PerlLock::Dist->init($p); 1 }, 'second init refused');
like($@, qr/already exists/, 'already exists message');

ok(!eval { PerlLock::Dist->build($p); 1 }, 'placeholder author refused');
like($@, qr/placeholder/, 'placeholder message');

my $json = JSON::PP->new->canonical->pretty;
my $c = $json->decode(slurp("$p/dist.json"));
$c->{author} = ['Jane Doe <jane@example.com>'];
$c->{repository} = 'https://example.com/foo.git';
$c->{prereqs} = { runtime => { requires => { 'Archive::Tar' => '1.00' } } };
spew("$p/dist.json", $json->encode($c));

local $ENV{SOURCE_DATE_EPOCH} = 1700000000;
my $r = PerlLock::Dist->build($p);
is($r->{prefix}, 'Foo-1.23', 'prefix');
ok(-f "$p/dist/Foo-1.23.tar.gz", 'tarball written');

my $t = Archive::Tar->new($r->{file});
my %n = map { $_ => 1 } $t->list_files;
ok($n{"Foo-1.23/$_"}, "contains $_") for qw(lib/Foo.pm lib/Foo/Bar.pm bin/foo-tool t/00-load.t Changes README cpanfile Makefile.PL META.json MANIFEST);
ok(!$n{'Foo-1.23/dist.json'}, 'dist.json not shipped');
ok(!$n{'Foo-1.23/lib/.hidden'}, 'dotfiles skipped');
ok(!$n{'Foo-1.23/tools/release'}, 'tools/ not shipped');

my ($pm) = $t->get_files('Foo-1.23/lib/Foo.pm');
is($pm->mtime, 1700000000, 'SOURCE_DATE_EPOCH used');
ok(!($pm->mode & 0111), 'module not executable');
my ($exe) = $t->get_files('Foo-1.23/bin/foo-tool');
ok($exe->mode & 0111, 'script executable');

my $meta = $json->decode($t->get_content('Foo-1.23/META.json'));
is($meta->{name}, 'Foo', 'meta name');
is($meta->{version}, '1.23', 'meta version');
is($meta->{abstract}, 'frobnicates things', 'abstract from POD');
is_deeply($meta->{author}, ['Jane Doe <jane@example.com>'], 'author');
is_deeply($meta->{license}, ['perl_5'], 'license');
is($meta->{release_status}, 'stable', 'stable release');
is($meta->{'meta-spec'}{version}, 2, 'meta-spec 2');
is($meta->{prereqs}{runtime}{requires}{'JSON::PP'}, '2.0', 'cpanfile runtime prereq');
is($meta->{prereqs}{runtime}{requires}{'Cmp::Range'}, '>= 1.5, < 2', 'range kept in META');
is($meta->{prereqs}{runtime}{requires}{'Archive::Tar'}, '1.00', 'dist.json prereq merged');
is($meta->{prereqs}{runtime}{requires}{perl}, '5.010', 'perl from cpanfile wins over min_perl');
is($meta->{prereqs}{runtime}{recommends}{'Foo::Rec'}, '0', 'recommends kept');
is($meta->{prereqs}{test}{requires}{'Test::Deep'}, '0', 'test prereq');
is($meta->{prereqs}{test}{requires}{'Test::More'}, '0', 'Test::More added');
is($meta->{prereqs}{configure}{requires}{'ExtUtils::MakeMaker'}, '0', 'MakeMaker configure prereq');
is($meta->{prereqs}{develop}{requires}{'Dev::Tool'}, '1', 'develop prereq');
is($meta->{resources}{repository}{url}, 'https://example.com/foo.git', 'repository');

my @manifest = split /\n/, $t->get_content('Foo-1.23/MANIFEST');
my @expected = sort map { s{\AFoo-1\.23/}{}r } keys %n;
is_deeply(\@manifest, \@expected, 'MANIFEST matches the tarball');

my $mk = $t->get_content('Foo-1.23/Makefile.PL');
like($mk, qr/NAME => 'Foo'/, 'Makefile.PL name');
like($mk, qr/EXE_FILES => \['bin\/foo-tool'\]/, 'Makefile.PL scripts');
like($mk, qr/'JSON::PP' => '2\.0'/, 'Makefile.PL runtime prereq');
like($mk, qr/'Cmp::Range' => '1\.5'/, 'range reduced for MakeMaker');
like($mk, qr/'Archive::Tar' => '1\.00'/, 'extra prereq in Makefile.PL');
spew("$p/Makefile.check.pl", $mk);
my $chk = `"$^X" -c "$p/Makefile.check.pl" 2>&1`;
like($chk, qr/syntax OK/, 'Makefile.PL compiles');

is(PerlLock::Dist::_mm_version('>= 1.5, < 2'), '1.5', 'mm version from range');
is(PerlLock::Dist::_mm_version('0.31'), '0.31', 'mm version plain');
is(PerlLock::Dist::_mm_version('== 1.0'), '0', 'mm version fallback');
is(PerlLock::Dist::dist_name('Foo::Bar'), 'Foo-Bar', 'dist name');

spew("$p/lib/Foo.pm", "package Foo;\nour \$VERSION = '1.23';\n1;\n");
ok(!eval { PerlLock::Dist->build($p); 1 }, 'missing abstract refused');
like($@, qr/no abstract found/, 'abstract message');

(my $dev = $FOO) =~ s/1\.23/1.23_01/;
spew("$p/lib/Foo.pm", $dev);
my $r2 = PerlLock::Dist->build($p);
ok(-f "$p/dist/Foo-1.23_01.tar.gz", 'underscore version tarball');
my $m2 = $json->decode(Archive::Tar->new($r2->{file})->get_content('Foo-1.23_01/META.json'));
is($m2->{release_status}, 'testing', 'underscore version is a testing release');

is(PerlLock::Env->find_up("$p/lib/Foo", 'dist.json'), Cwd::abs_path($p), 'find_up walks upward');

{
    my ($out, $err) = ('', '');
    open my $o, '>', \$out; open my $e, '>', \$err;
    my $cli = PerlLock::CLI->new(cwd => "$p/lib", out => $o, err => $e);
    is($cli->run('dist'), 0, 'CLI dist from a subdirectory') or diag $err;
    like($out, qr/built .*Foo-1\.23_01\.tar\.gz/, 'CLI reports the file');

    my $q = tempdir(CLEANUP => 1);
    spew("$q/lib/Foo.pm", $FOO);
    $cli = PerlLock::CLI->new(cwd => $q, out => $o, err => $e);
    is($cli->run('dist', '--init'), 0, 'CLI --init');
    ok(-f "$q/dist.json", 'dist.json created');
    is($cli->run('dist'), 1, 'CLI build refuses the placeholder author');
    like($err, qr/placeholder/, 'CLI placeholder message');
}

done_testing;
