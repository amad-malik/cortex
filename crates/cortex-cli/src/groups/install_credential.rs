use crate::host::install_credential;
use crate::registry::Group;

pub(crate) fn group() -> Group {
    Group {
        name: install_credential::COMMAND,
        implements: &[],
        commands: || vec![install_credential::command()],
        run: |ctx, _, args| {
            Ok(install_credential::run(args, ctx.env, None, |output| {
                output.exit
            }))
        },
    }
}
