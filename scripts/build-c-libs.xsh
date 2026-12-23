##! Build zlib's or libcurl's static archive from source with Buildlib's typed C build module.
use c_build as make

const ZLIB_SOURCES: List[Path] = [
  p"adler32.c",
  p"crc32.c",
  p"deflate.c",
  p"infback.c",
  p"inffast.c",
  p"inflate.c",
  p"inftrees.c",
  p"trees.c",
  p"zutil.c",
  p"compress.c",
  p"uncompr.c",
  p"gzclose.c",
  p"gzlib.c",
  p"gzread.c",
  p"gzwrite.c",
]

pure makefile_words(text: Str, name: Str) -> List[Str] {
  let prefix = f"{name} = "
  var value = ""
  for line in text.split("\n") {
    if line.starts_with(prefix) {
      value = line[prefix.count_chars()..]
      break
    }
  }
  value.words()
}

if args.len() != 4 {
  eprint "usage: xsh scripts/build-c-libs.xsh <zlib|curl> <triple> <source> <prefix>"
  exit 2
}
let mode = args[0]
let triple = args[1]
let source = fp"{args[2]}"
let prefix = fp"{args[3]}"
let jobs = make.jobs()?
let tool = (e"CC" ?? "cc").words()
let cc = if "/" in tool[0] { fp"{tool[0]}" } else { process.which(tool[0])? }

if mode == "zlib" {
  let zconf = fp"{source}/zconf.h.in".read_text()?
    .replace(
      "#if HAVE_UNISTD_H-0     /* may be set to #if 1 by ./configure */",
      with: "#if 1     /* was set to #if 1 by ./configure */",
    )
    .replace(
      "#if HAVE_STDARG_H-0     /* may be set to #if 1 by ./configure */",
      with: "#if 1     /* was set to #if 1 by ./configure */",
    )
  fp"{source}/zconf.h".write(zconf)?
  let cflags = (e"CFLAGS" ?? "-O3 -fPIC -DNDEBUG").words().extend(tool[1..])
  let out_dir = fp"{source}/build/zlib"
  let out = fp"{source}/build/libz.a"
  let compiled = make.compile_c_tasks(
    cc,
    triple,
    cflags,
    ["-D_LARGEFILE64_SOURCE=1", "-DHAVE_HIDDEN"],
    [],
    source,
    ZLIB_SOURCES,
    out_dir,
  )
  let archive = make.link_archive_task(cc, compiled.objects, out, compiled.deps)
  make.run_tasks(compiled.tasks.push(archive), jobs)?
  fs.install(out, fp"{prefix}/lib/libz.a", 0o644, parents: true, overwrite: true)?
  fs.install(fp"{source}/zlib.h", fp"{prefix}/include/zlib.h", 0o644, parents: true, overwrite: true)?
  fs.install(fp"{source}/zconf.h", fp"{prefix}/include/zconf.h", 0o644, parents: true, overwrite: true)?
  print f"Built {out}"
} else if mode == "curl" {
  let makefile = fp"{source}/lib/Makefile".read_text()?
  let lib_dir = fp"{source}/lib"
  let cflags = makefile_words(makefile, "CFLAGS")
    .extend(tool[1..])
    .extend(makefile_words(makefile, "CFLAG_CURL_SYMBOL_HIDING"))
  let includes = [
    f"-I{fp"{source}/include"}",
    f"-I{lib_dir}",
    f"-I{source}",
  ].extend(makefile_words(makefile, "CPPFLAGS"))
  let sources = make.discover_sources(lib_dir, ["c"], exclude: [p"dllmain.c"])?
  let out_dir = fp"{source}/build/libcurl"
  let out = fp"{source}/build/libcurl.a"
  let compiled = make.compile_c_tasks(
    cc,
    triple,
    cflags,
    ["-DHAVE_CONFIG_H", "-DBUILDING_LIBCURL", "-DCURL_STATICLIB", "-DCURL_HIDDEN_SYMBOLS"],
    includes,
    lib_dir,
    sources,
    out_dir,
  )
  let archive = make.link_archive_task(cc, compiled.objects, out, compiled.deps)
  make.run_tasks(compiled.tasks.push(archive), jobs)?
  fs.install(out, fp"{prefix}/lib/libcurl.a", 0o644, parents: true, overwrite: true)?
  make.install_header_tree(
    fp"{source}/include/curl",
    fp"{prefix}/include/curl",
    exclude: [p"Makefile.am", p"Makefile.in"],
  )?
  fs.install(fp"{source}/curl-config", fp"{prefix}/bin/curl-config", 0o755, parents: true, overwrite: true)?
  print f"Built {out}"
} else {
  eprint "usage: xsh scripts/build-c-libs.xsh <zlib|curl> <triple> <source> <prefix>"
  exit 2
}
