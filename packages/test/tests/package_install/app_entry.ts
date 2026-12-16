const app_entry = `<Module>
    <Call fn="main" in={$in} />

    <Return value={$ctx.main} />
</Module>
`

export default app_entry
