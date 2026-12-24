enum LanguageId {
  python,
  cpp,
  rust,
  go,
  java,
  kotlin,
  javascript,
  typescript,
  lua,
  csharp,
  ruby,
  php,
  zig,
  bash,
  nex,
}

enum LanguageInstaller { python, cpp }

typedef LanguageOption = ({LanguageId id, String name, String description});

const languageCatalog = <LanguageOption>[
  (
    id: LanguageId.python,
    name: 'Python 3',
    description: 'Project scripting and automation'
  ),
  (
    id: LanguageId.cpp,
    name: 'C++17 (clang++)',
    description: 'Native programs and sample compilation'
  ),
  (id: LanguageId.rust, name: 'Rust', description: 'Systems development'),
  (
    id: LanguageId.go,
    name: 'Go',
    description: 'Services and command-line tools'
  ),
  (id: LanguageId.java, name: 'Java', description: 'JVM applications'),
  (
    id: LanguageId.kotlin,
    name: 'Kotlin',
    description: 'JVM and multiplatform development'
  ),
  (
    id: LanguageId.javascript,
    name: 'JavaScript (Node.js)',
    description: 'Server-side development and scripting'
  ),
  (
    id: LanguageId.typescript,
    name: 'TypeScript',
    description: 'Typed JavaScript development'
  ),
  (id: LanguageId.lua, name: 'Lua', description: 'Game scripting'),
  (
    id: LanguageId.csharp,
    name: 'C#',
    description: 'Game and application development'
  ),
  (
    id: LanguageId.ruby,
    name: 'Ruby',
    description: 'Scripting and web development'
  ),
  (id: LanguageId.php, name: 'PHP', description: 'Server-side web development'),
  (id: LanguageId.zig, name: 'Zig', description: 'Systems development'),
  (id: LanguageId.bash, name: 'Bash', description: 'Shell scripting option'),
  (id: LanguageId.nex, name: 'Nex', description: '3D scene language'),
];

const languageInstallers = {
  LanguageId.python: LanguageInstaller.python,
  LanguageId.cpp: LanguageInstaller.cpp,
};
