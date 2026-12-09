// Presses the button in Tidy's window whose title or accessibility identifier matches the first argument.
// With no argument, lists the buttons it can see.
function label(element) {
    for (const key of ['AXTitle', 'AXDescription', 'AXLabel', 'AXIdentifier']) {
        try { const value = element.attributes.byName(key).value(); if (value) return String(value) } catch (e) {}
    }
    return ''
}
function run(argv) {
    const proc = Application('System Events').processes.byName('Tidy')
    proc.frontmost = true
    const seen = []
    for (const element of proc.windows[0].entireContents()) {
        let role
        try { role = element.role() } catch (e) { continue }
        if (role !== 'AXButton') continue
        const title = label(element)
        seen.push(title)
        if (argv.length && title === argv[0]) { element.actions.byName('AXPress').perform(); return 'clicked ' + title }
    }
    if (argv.length) throw new Error('No button named ' + argv[0] + '. Saw: ' + seen.join(', '))
    return seen.join('\n')
}
