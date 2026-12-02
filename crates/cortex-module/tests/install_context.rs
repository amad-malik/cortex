//! H2 separate installation context; cells first, no execution before actual the maintainer END.
use cortex_module::installation::{Ctx, Principal};
use cortex_types::{
    InstallationId, InstallationLabel, InstallationPrincipalId, RequestId, TokenId,
};

#[test]
fn ic_install_ctx_freezes_the_verified_installation_authority_and_request_across_clones() {
    let principal = Principal {
        principal: InstallationPrincipalId::parse("0193e6a0-0000-7000-8000-000000000001").unwrap(),
        installation: InstallationId::parse("0193e6a0-0000-7000-8000-000000000002").unwrap(),
        label: InstallationLabel::Kos,
        token: TokenId::parse("0193e6a0-0000-7000-8000-000000000003").unwrap(),
        generation: 7,
        overlap_old: true,
    };
    let request = RequestId::parse("0193e6a0-0000-7000-8000-000000000004").unwrap();
    let original = Ctx::new(principal.clone(), request);
    let cloned = original.clone();
    for ctx in [&original, &cloned] {
        assert_eq!(ctx.principal(), &principal);
        assert_eq!(ctx.request_id(), request);
        assert_eq!(ctx.principal().scope_class(), "install");
    }
}
