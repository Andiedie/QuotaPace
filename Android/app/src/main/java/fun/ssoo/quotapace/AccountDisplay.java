package fun.ssoo.quotapace;

/** Retain disclosure keys and visibility in memory, never the account objects or views. */
final class AccountDisplay {
    final java.util.Set<String> expanded = new java.util.HashSet<>();
    private boolean hidden;

    void toggle() { hidden = !hidden; }
    String action() { return hidden ? "显示邮箱" : "隐藏邮箱"; }
    int icon() { return hidden ? R.drawable.ic_eye_off : R.drawable.ic_eye; }
    String remark(Store.Account account) {
        if (hidden) return null;
        String value = account.remark;
        return value == null || value.isEmpty() ? null : value;
    }
    String address(Store.Account account) {
        if (remark(account) == null) return null;
        String mail = account.email == null ? "" : account.email.trim();
        return mail.isEmpty() ? null : mail;
    }
    String name(Store.Account account) {
        if (hidden) return "账号 " + (account.index + 1);
        String remark = remark(account);
        if (remark == null) return account.label;
        String address = address(account);
        return address == null ? remark : remark + "  " + address;
    }
}
