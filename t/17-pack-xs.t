use strict;
use warnings;
use Test::More;
use lib 'lib';
use Config;
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use PerlLock::Pack;

sub spew {
    my ($p, $t) = @_;
    my ($dir) = $p =~ m{\A(.*)/[^/]+\z};
    make_path($dir) if defined $dir && !-d $dir;
    open my $f, '>', $p or die "$p: $!";
    print {$f} $t;
    close $f;
}
sub slurp { open my $f, '<', $_[0] or die "$_[0]: $!"; local $/; <$f> }

my $arch = $Config{archname};
my $lib  = tempdir(CLEANUP => 1);
spew("$lib/App/Util.pm", "package App::Util;\n1;\n");
spew("$lib/Maybe.pm", "package Maybe;\nbootstrap Maybe;\n1;\n");
spew("$lib/Foo/Bar.pm", "package Foo::Bar;\n1;\n");
spew("$lib/auto/Foo/Bar/Bar.so", "binary");
spew("$lib/$arch/DBI.pm", "package DBI;\nrequire XSLoader;\n1;\n");
spew("$lib/$arch/DBI/DBD.pm", "package DBI::DBD;\n1;\n");
spew("$lib/$arch/auto/DBI/DBI.so", "binary");
my @dirs = ($lib, "$lib/$arch");

my ($mods, $res) = PerlLock::Pack->collect_modules(\@dirs);
is_deeply([ sort keys %$mods ], ['App/Util.pm', 'Maybe.pm'], 'XS modules and their pure parts are not collected');
is_deeply([ map { $_->{module} } @{ $res->{xs} } ], ['DBI', 'Foo::Bar'], 'XS modules reported');
is_deeply($res->{children}, ['DBI/DBD.pm'], 'pure parts of an XS distribution are left out');
is_deeply([ map { $_->{module} } @{ $res->{maybe} } ], ['Maybe'], 'marker without library is a maybe');

my $scalar = PerlLock::Pack->collect_modules(\@dirs);
is(ref $scalar, 'HASH', 'scalar context still returns the module map');

ok(!eval { PerlLock::Pack->collect_modules(\@dirs, strict_xs => 1); 1 }, 'strict mode refuses XS');
like($@, qr/DBI/, 'strict error names DBI');
like($@, qr/cannot be packed/, 'strict error explains');

my $script = "$lib/app.pl";
spew($script, "#!/usr/bin/perl\nuse App::Util;\nprint 1;\n");
my $out = "$lib/out/app";
my ($n, $st) = PerlLock::Pack->pack_script(script => $script, libs => \@dirs, output => $out);
is($n, 2, 'two pure modules packed');
my $packed = slurp($out);
like($packed, qr/^# Not packed \(must be installed where this file runs\): DBI, Foo::Bar$/m, 'header names the XS modules');
unlike($packed, qr/\$F\{'DBI\.pm'\}/, 'DBI.pm not embedded');
unlike($packed, qr/\$F\{'DBI\/DBD\.pm'\}/, 'DBI::DBD not embedded');
unlike($packed, qr/\$F\{'Foo\/Bar\.pm'\}/, 'Foo::Bar not embedded');
like($packed, qr/\$F\{'App\/Util\.pm'\}/, 'pure module embedded');
is_deeply($st->{xs_modules}, ['DBI', 'Foo::Bar'], 'stats list the XS modules');
ok(scalar @{ $st->{warnings} }, 'warnings produced');
ok((grep { /DBI::DBD/ } @{ $st->{warnings} }), 'warning mentions the left-out pure parts');
is(system($^X, '-c', $out), 0, 'packed file compiles');

my $clean = tempdir(CLEANUP => 1);
spew("$clean/App/Util.pm", "package App::Util;\n1;\n");
spew("$clean/app.pl", "use App::Util;\nprint 1;\n");
my ($n2, $st2) = PerlLock::Pack->pack_script(script => "$clean/app.pl", libs => [$clean], output => "$clean/o/app");
unlike(slurp("$clean/o/app"), qr/Not packed/, 'no header for pure-Perl packs');
is_deeply($st2->{xs_modules}, [], 'no XS modules');
is_deeply($st2->{warnings}, [], 'no warnings');

my $stray = tempdir(CLEANUP => 1);
spew("$stray/App/Util.pm", "package App::Util;\n1;\n");
spew("$stray/stray.so", "binary");
my (undef, $r3) = PerlLock::Pack->collect_modules([$stray]);
is_deeply($r3->{unmatched}, ["$stray/stray.so"], 'stray compiled file reported');
ok(!eval { PerlLock::Pack->collect_modules([$stray], strict_xs => 1); 1 }, 'strict refuses stray compiled files');

done_testing;
