package com.nexus.runtime

object TermuxIndex {
    data class Entry(val filename: String?, val deps: List<String>)

    fun parse(index: String): Map<String, Entry> {
        val map = HashMap<String, Entry>()
        var name: String? = null
        var filename: String? = null
        val deps = ArrayList<String>()
        fun flush() {
            val n = name
            if (n != null) map[n] = Entry(filename, ArrayList(deps))
            name = null
            filename = null
            deps.clear()
        }
        for (line in index.lineSequence()) {
            when {
                line.isEmpty() -> flush()
                line.startsWith("Package: ") -> name = line.substring(9).trim()
                line.startsWith("Filename: ") -> filename = line.substring(10).trim()
                line.startsWith("Pre-Depends: ") -> deps.addAll(depNames(line.substring(13)))
                line.startsWith("Depends: ") -> deps.addAll(depNames(line.substring(9)))
            }
        }
        flush()
        return map
    }

    fun depNames(raw: String): List<String> =
        raw.split(',').mapNotNull { part ->
            val first = part.substringBefore('|').trim()
            val name = first.substringBefore(' ').substringBefore('(').trim()
            if (name.isEmpty()) null else name
        }

    fun installOrder(entries: Map<String, Entry>, root: String): List<String> {
        val order = ArrayList<String>()
        val visited = HashSet<String>()
        fun visit(pkg: String) {
            if (!visited.add(pkg)) return
            val entry = entries[pkg] ?: return
            for (dep in entry.deps) visit(dep)
            order.add(pkg)
        }
        visit(root)
        return order
    }
}
