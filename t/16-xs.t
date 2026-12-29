use strict;
use warnings;
use Test::More;
use lib 'lib';
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use PerlLock::XS;

sub spew {
    my ($path, $text) = @_;
    my ($dir) = $path =~ m{\A(.*)/[^/]+\z};
    make_path($dir) if defined $dir && !-d $dir;
    open my $f, '>', $path or die "$path: $!";
    print {$f} $text;
    close $f;
}

my $d = tempdir(CLEANUP => 1);
spew("$d/lib/auto/Foo/Bar/Bar.so", "binary");
spew("$d/lib/Foo/Bar.pm", "package Foo::Bar;\nrequire XSLoader;\nXSLoader::load('Foo::Bar');\n1;\n");
spew("$d/lib/Pure.pm", "package Pure;\n1;\n\n=head1 NOTES\n\nUnlike XSLoader::load users this is pure Perl.\n\n=cut\n");
spew("$d/lib/Maybe.pm", "package Maybe;\nbootstrap Maybe;\n1;\n");
spew("$d/lib/Comment.pm", "package Comment;\n# XSLoader::load is not used here\n1;\n");

my %files = map { $_ => "$d/lib/$_" } qw(Foo/Bar.pm Pure.pm Maybe.pm Comment.pm);
my $r = PerlLock::XS->classify(\%files, inc => ["$d/lib"]);

is_deeply([ map { $_->{module} } @{ $r->{xs} } ], ['Foo::Bar'], 'compiled module detected as XS');
like($r->{xs}[0]{library}, qr{auto/Foo/Bar/Bar\.so\z}, 'library path reported');
is_deeply([ sort @{ $r->{pure} } ], ['Comment.pm', 'Pure.pm'], 'POD and comments do not count as XS');
is_deeply([ map { $_->{module} } @{ $r->{maybe} } ], ['Maybe'], 'marker without library is a maybe');
is_deeply($r->{exclude}, ['Foo/Bar.pm'], 'XS modules are excluded from embedding');

my $e = PerlLock::XS->explain($r, strict => 1);
like($e->{error}, qr/Foo::Bar/, 'strict error names the module');
like($e->{error}, qr/cannot be packed/, 'strict error explains the problem');
like($e->{error}, qr/--strict-xs/, 'strict error mentions the option');
like($e->{warnings}[0], qr/Maybe/, 'maybe module produces a warning');

my $ok = PerlLock::XS->classify({ 'Pure.pm' => "$d/lib/Pure.pm" }, inc => ["$d/lib"]);
ok(!defined PerlLock::XS->explain($ok, strict => 1)->{error}, 'pure-Perl set has no error');

my $dflt = PerlLock::XS->explain($r);
ok(!defined $dflt->{error}, 'default mode never refuses');
like($dflt->{warnings}[0], qr/Not packed.*Foo::Bar/s, 'default mode warns about the XS module');
is_deeply($dflt->{external}, ['Foo::Bar'], 'external list names the XS module');
is(PerlLock::XS->header_comment($r),
   "# Not packed (must be installed where this file runs): Foo::Bar\n", 'header comment');
is(PerlLock::XS->header_comment($ok), '', 'no header comment for pure Perl');

SKIP: {
    require POSIX;
    my $lib = PerlLock::XS->find_library('POSIX.pm');
    skip 'POSIX has no compiled library here', 2 unless $lib;
    my $c = PerlLock::XS->classify({ 'POSIX.pm' => $INC{'POSIX.pm'} });
    is(scalar @{ $c->{core_xs} }, 1, 'POSIX is core XS');
    is(scalar @{ $c->{xs} }, 0, 'core XS is not a packing error');
}

done_testing;
