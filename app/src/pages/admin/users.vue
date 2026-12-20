<template>
    <v-card>
        <v-card-title>
            {{ $t('admin.users.title') }}
            <v-btn color="primary" @click="showAddUserDialog = true" class="ml-4">
                <v-icon left>mdi-account-plus</v-icon>
                {{ $t('admin.users.add_user') }}
            </v-btn>
        </v-card-title>
        <v-card-subtitle class="pb-0">
            {{ $t('appHeader.accountManagementDesc') }}
        </v-card-subtitle>
        <v-card-actions class="pa-4 flex-wrap">
            <v-btn
                color="primary"
                class="rounded-btn flex-shrink-0"
                :disabled="selected.length === 0"
                @click="openBatchPermissionDialog"
            >
                <v-icon left small>mdi-shield-account</v-icon>
                {{ $t('admin.users.batch_set_permissions') }}
            </v-btn>
            <span v-if="selected.length" class="batch-selected-count mx-2">
                {{ $t('admin.users.batch_selected', { count: selected.length }) }}
            </span>
            <v-text-field
                v-model="searchKeyword"
                :label="$t('admin.users.search_placeholder')"
                :maxlength="20"
                dense
                outlined
                hide-details
                single-line
                append-icon="mdi-magnify"
                class="user-search-field ml-3"
                @keydown.enter.prevent="onSearchEnter"
                @click:append="applySearch"
            ></v-text-field>
        </v-card-actions>
        <v-data-table
            v-model="selected"
            :headers="headers"
            :items="items"
            :options.sync="options"
            :server-items-length="total"
            :loading="loading"
            :items-per-page="10"
            :footer-props="{ 'items-per-page-options': [10, 50, 100, 500, 1000] }"
            item-key="id"
            show-select
            :expanded="expandedItems"
            class="elevation-1"
        >
            <template v-slot:item.age="{ item }">
                <!-- r11：库里存出生年份，年龄实时算出——否则跨年不会长大。
                     未填（birth_year=0）不显示「未填」文案，但必须能就地补填。
                     r12 修正：之前只渲染一个「—」字符，命中区只有 12×20px，
                     鼠标根本瞄不准（用户反馈「点不动」）。改成整格都是命中区，
                     并给一个明确的「补填」提示，点哪都能开对话框。 -->
                <span v-if="item.birth_year">
                    {{ item.age }}
                    <span class="grey--text text-caption">({{ item.birth_year }})</span>
                </span>
                <a
                    v-else-if="!item.is_admin"
                    class="age-unset"
                    :title="$t('admin.users.change_age')"
                    @click.stop.prevent="openChangeAgeDialog(item)"
                >{{ $t('admin.users.age_fill') }}</a>
                <span v-else class="grey--text">—</span>
            </template>
            <template v-slot:item.total_reading_seconds="{ item }">
                {{ (item.total_reading_seconds / 3600).toFixed(1) }}
            </template>
            <template v-slot:item.download_quota="{ item }">
                {{ item.download_quota_used || 0 }}/{{ item.download_quota_limit ? item.download_quota_limit : '∞' }}
            </template>
            <template v-slot:item.detail="{ item }">
                <div>
                    <span v-if="item.extra.upload_history_count"> {{ $t('admin.users.upload_cnt', { count: item.extra.upload_history_count }) }} </span>
                </div>
                <v-btn small color="primary" class="rounded-btn" @click="toggleStatsDetail(item)">
                    {{ expandedUserId === item.id ? $t('admin.users.collapse_detail') : $t('admin.users.expand_detail') }}
                </v-btn>
            </template>
            <template v-slot:expanded-item="{ headers, item }">
                <td :colspan="headers.length + 1" v-if="expandedUserId === item.id">
                    <div class="user-detail-banner">
                        <div class="user-detail-item">
                            <div class="user-detail-label">{{ $t('admin.users.provider') }}</div>
                            <div class="user-detail-value">{{ item.provider }}</div>
                        </div>
                        <div class="user-detail-item">
                            <div class="user-detail-label">{{ $t('admin.users.create_time') }}</div>
                            <div class="user-detail-value">{{ splitDateTime(item.create_time).date }} {{ splitDateTime(item.create_time).time }}</div>
                        </div>
                        <div class="user-detail-item">
                            <div class="user-detail-label">{{ $t('admin.users.access_time') }}</div>
                            <div class="user-detail-value">{{ splitDateTime(item.access_time).date }} {{ splitDateTime(item.access_time).time }}</div>
                        </div>
                        <div class="user-detail-item">
                            <div class="user-detail-label">{{ $t('admin.users.login_ip') }}</div>
                            <div class="user-detail-value">{{ item.extra.login_ip }}</div>
                        </div>
                    </div>
                    <reading-stats-banner :uid="item.id" :show-title="false" />
                </td>
            </template>
            <template v-slot:item.actions="{ item }">
                <!-- §管理员行不收设置项§（r9）管理员不该被别人的设置项约束：
                     阅读范围、下载配额、禁止评论这些「限制」类操作对管理员一律
                     不显示；能显示出来就说明后端也拦不住（后端已加同样的保护）。
                     管理员只剩「账号凭据」两项：修改用户名、修改密码。 -->
                <v-menu offset-y right v-if="!item.is_admin">
                    <template v-slot:activator="{ on }">
                        <v-btn color="#1B813E" class="white--text rounded-btn" small v-on="on">{{ $t('admin.users.modify_permissions') }} <v-icon small>mdi-dots-vertical</v-icon></v-btn>
                    </template>
                    <v-list dense>
                        <template v-for="perm in permissions">
                            <v-list-item :key="'disable-' + perm.name" v-if="item[perm.name]">
                                <v-list-item-title>
                                    <v-icon color="success">mdi-account-check</v-icon> {{ $t('admin.users.allowed', { permission: perm.text }) }}
                                </v-list-item-title>
                                <v-list-item-action>
                                    <v-btn
                                        text
                                        small
                                        color="error"
                                        @click="
                                            setuser(item.id, { permission: perm.code.toUpperCase() });
                                            item[perm.name] = !item[perm.name];
                                        "
                                    >
                                        {{ $t('admin.users.disable') }}
                                    </v-btn>
                                </v-list-item-action>
                            </v-list-item>
                            <v-list-item :key="'enable-' + perm.name" v-else>
                                <v-list-item-title
                                    ><v-icon color="danger">mdi-account-remove</v-icon> {{ $t('admin.users.prohibited', { permission: perm.text }) }}
                                </v-list-item-title>
                                <v-list-item-action>
                                    <v-btn
                                        text
                                        small
                                        color="primary"
                                        @click="
                                            setuser(item.id, { permission: perm.code.toLowerCase() });
                                            item[perm.name] = !item[perm.name];
                                        "
                                    >
                                        {{ $t('admin.users.enable') }}
                                    </v-btn>
                                </v-list-item-action>
                            </v-list-item>
                        </template>
                    </v-list>
                </v-menu>
                <v-btn small color="primary" class="white--text rounded-btn" @click="openReadingRangeDialog(item)" v-if="allowReadRangeSetting && !item.is_admin">{{ $t('admin.users.set_reading_range') }}</v-btn>
                <v-btn small color="#1B813E" class="white--text rounded-btn" v-if="enableDownloadQuota && !item.is_admin" @click="openDownloadQuotaMenu(item, $event)">{{ $t('admin.users.set_download_quota') }}</v-btn>
                <v-menu
                    v-if="enableDownloadQuota"
                    v-model="item._quotaMenuOpen"
                    absolute
                    :position-x="quotaMenuX"
                    :position-y="quotaMenuY"
                    :close-on-content-click="false"
                >
                    <v-card min-width="300">
                        <v-card-text class="pb-0">
                            <v-form :ref="'downloadQuotaForm-' + item.id">
                                <v-text-field
                                    v-model.number="item._quotaEditValue"
                                    :label="$t('admin.users.download_quota_label')"
                                    type="number"
                                    min="-1"
                                    max="1000"
                                    :rules="[rules.downloadQuota]"
                                    autofocus
                                    class="quota-input"
                                ></v-text-field>
                            </v-form>
                        </v-card-text>
                        <v-card-actions>
                            <v-spacer></v-spacer>
                            <v-btn text @click="item._quotaMenuOpen = false">{{ $t('admin.users.cancel') }}</v-btn>
                            <v-btn color="primary" @click="saveDownloadQuota(item)" :loading="savingDownloadQuota">{{ $t('admin.users.save') }}</v-btn>
                        </v-card-actions>
                    </v-card>
                </v-menu>
                <v-menu offset-y right>
                    <template v-slot:activator="{ on }">
                        <v-btn color="primary" class="rounded-btn" small v-on="on">{{ $t('admin.users.account_management') }} <v-icon small>mdi-dots-vertical</v-icon></v-btn>
                    </template>
                    <v-list dense>
                        <!-- §管理员行只剩账号凭据§（r9）管理员不该被别人「限制」，
                             激活/取消管理员/禁止评论/删除用户这些都不该出现在管理员
                             行上；管理员之间只有「改用户名、改密码」两件事可做。 -->
                        <v-list-item
                            v-if="!item.is_active && !item.is_admin"
                            @click="
                                setuser(item.id, { active: true });
                                item.is_active = true;
                            "
                        >
                            <v-list-item-title> {{ $t('admin.users.activate_account') }} </v-list-item-title>
                        </v-list-item>
                        <v-list-item
                            v-if="item.is_admin && item.id !== currentUserId"
                            @click="
                                setuser(item.id, { admin: false });
                                item.is_admin = !item.is_admin;
                            "
                        >
                            <v-list-item-title> {{ $t('admin.users.remove_admin') }} </v-list-item-title>
                        </v-list-item>
                        <v-list-item
                            v-else
                            @click="
                                setuser(item.id, { admin: true });
                                item.is_admin = item.is_admin = !item.is_admin;
                            "
                        >
                            <v-list-item-title> {{ $t('admin.users.set_admin') }} </v-list-item-title>
                        </v-list-item>
                        <v-list-item
                            v-if="item.allow_review === false && !item.is_admin"
                            @click="
                                setuser(item.id, { allow_review: true });
                                item.allow_review = true;
                            "
                        >
                            <v-list-item-title> {{ $t('admin.users.unban_review') }} </v-list-item-title>
                        </v-list-item>
                        <v-list-item
                            v-else-if="!item.is_admin"
                            @click="
                                setuser(item.id, { allow_review: false });
                                item.allow_review = false;
                            "
                        >
                            <v-list-item-title> {{ $t('admin.users.ban_review') }} </v-list-item-title>
                        </v-list-item>
                        <!-- §出生年份（r11）§ 注册时填错、或老用户 birth_year=0
                             未填，管理员在这里补正，方便按年龄分组限额。
                             管理员行不出现（属设置类，后端白名单同样拦）。 -->
                        <v-list-item
                            v-if="!item.is_admin"
                            @click="openChangeAgeDialog(item)"
                        >
                            <v-list-item-title> {{ $t('admin.users.change_age') }} </v-list-item-title>
                        </v-list-item>
                        <v-list-item
                            @click="openChangeUsernameDialog(item)"
                        >
                            <v-list-item-title> {{ $t('admin.users.change_username') }} </v-list-item-title>
                        </v-list-item>
                        <v-list-item
                            @click="openChangePasswordDialog(item)"
                        >
                            <v-list-item-title> {{ $t('admin.users.change_password') }} </v-list-item-title>
                        </v-list-item>
                        <!-- 自己不能删自己：留着也只能点出一句报错 -->
                        <v-list-item
                            v-if="item.id !== currentUserId"
                            @click="confirmDeleteUser(item)"
                        >
                            <v-list-item-title> {{ $t('admin.users.delete_user') }} </v-list-item-title>
                        </v-list-item>
                    </v-list>
                </v-menu>
            </template>
        </v-data-table>

        <!-- Reading Range Dialog -->
        <reading-range-dialog
            ref="readingRangeDialog"
            :saving="savingReadingRange"
            @save="saveReadingRange"
        ></reading-range-dialog>

        <!-- Change Age Dialog -->
        <AppDialog
            v-model="showChangeAgeDialog"
            type="action"
            :title="$t('admin.users.change_age_dialog_title')"
            max-width="420px"
            dismiss-icon
            :confirm-text="$t('admin.users.change_age_save')"
            :confirm-loading="changingAge"
            @dismiss="closeChangeAgeDialog"
            @confirm="submitChangeAge"
        >
            <v-form ref="changeAgeForm" @submit.prevent="submitChangeAge">
                <v-text-field
                    v-model="changeAge.value"
                    :label="$t('signup.birthYear')"
                    type="number"
                    :min="birthYearMin"
                    :max="birthYearMax"
                    prepend-icon="mdi-cake-variant"
                    :rules="rulesBirthYear"
                    :hint="$t('signup.birthYearHint')"
                    persistent-hint
                    autofocus
                    required
                ></v-text-field>
                <div v-if="changeAgePreview > 0" class="text-caption grey--text">
                    {{ $t('signup.birthYearPreview', { age: changeAgePreview, year: birthYearMax }) }}
                </div>
            </v-form>
            <v-alert v-if="changeAgeError" type="error" class="mt-2">{{ changeAgeError }}</v-alert>
        </AppDialog>

        <!-- Change Username Dialog -->
        <AppDialog
            v-model="showChangeUsernameDialog"
            type="action"
            :title="$t('admin.users.change_username_dialog_title')"
            max-width="420px"
            dismiss-icon
            :confirm-text="$t('admin.users.change_username_save')"
            :confirm-loading="changingUsername"
            @dismiss="closeChangeUsernameDialog"
            @confirm="submitChangeUsername"
        >
            <v-form ref="changeUsernameForm" @submit.prevent="submitChangeUsername">
                <v-text-field
                    v-model="changeUsername.username"
                    :label="$t('admin.users.username')"
                    type="text"
                    prepend-icon="mdi-account"
                    autocomplete="off"
                    :rules="[rules.username]"
                    :hint="$t('admin.users.change_username_hint')"
                    persistent-hint
                    required
                ></v-text-field>
            </v-form>
            <v-alert v-if="changeUsernameError" type="error" class="mt-4">{{ changeUsernameError }}</v-alert>
        </AppDialog>

        <!-- Change Password Dialog -->
        <AppDialog
            v-model="showChangePasswordDialog"
            type="action"
            :title="$t('admin.users.change_password_dialog_title')"
            max-width="420px"
            dismiss-icon
            :confirm-text="$t('admin.users.change_password_save')"
            :confirm-loading="changingPassword"
            @dismiss="closeChangePasswordDialog"
            @confirm="submitChangePassword"
        >
            <v-form ref="changePasswordForm" @submit.prevent="submitChangePassword">
                <v-text-field
                    v-model="changePassword.password"
                    :label="$t('admin.users.new_password')"
                    type="password"
                    prepend-icon="mdi-lock"
                    autocomplete="new-password"
                    :rules="rulesPass"
                    :hint="$t('signup.passwordHint')"
                    persistent-hint
                    required
                ></v-text-field>
                <v-text-field
                    v-model="changePassword.password2"
                    :label="$t('admin.users.confirm_new_password')"
                    type="password"
                    prepend-icon="mdi-lock-outline"
                    autocomplete="new-password2"
                    :rules="[validateChangePassword]"
                    required
                ></v-text-field>
            </v-form>
            <v-alert v-if="changePasswordError" type="error" class="mt-2">{{ changePasswordError }}</v-alert>
        </AppDialog>

        <!-- Add User Dialog -->
        <AppDialog
            v-model="showAddUserDialog"
            type="action"
            :title="$t('admin.users.add_user')"
            max-width="500px"
            dismiss-icon
            :confirm-text="$t('admin.users.add')"
            :confirm-loading="addingUser"
            @dismiss="closeAddUserDialog"
            @confirm="addUser"
        >
            <v-form ref="addUserForm" @submit.prevent="addUser">
                <v-text-field
                    required
                    prepend-icon="mdi-account"
                    v-model="newUser.username"
                    :label="$t('admin.users.username')"
                    type="text"
                    autocomplete="new-username"
                    :rules="[rules.user]"
                ></v-text-field>
                <v-text-field
                    required
                    prepend-icon="mdi-lock"
                    v-model="newUser.password"
                    :label="$t('admin.users.password')"
                    type="password"
                    autocomplete="new-password"
                    :rules="rulesPass"
                    :hint="$t('signup.passwordHint')"
                    persistent-hint
                ></v-text-field>
                <v-text-field
                    required
                    prepend-icon="mdi-lock"
                    v-model="newUser.password2"
                    :label="$t('admin.users.confirm_password')"
                    type="password"
                    autocomplete="new-password2"
                    :rules="[validatePassword]"
                ></v-text-field>
                <v-text-field
                    required
                    prepend-icon="mdi-account-outline"
                    v-model="newUser.nickname"
                    :label="$t('admin.users.nickname')"
                    type="text"
                    autocomplete="new-nickname"
                    :rules="[rules.nick]"
                ></v-text-field>
                <v-text-field
                    required
                    prepend-icon="mdi-email"
                    v-model="newUser.email"
                    :label="$t('admin.users.email')"
                    type="text"
                    autocomplete="new-email"
                    :rules="[rules.email]"
                ></v-text-field>
                <!-- r11：出生年份（与用户自行注册一致，必填） -->
                <v-text-field
                    required
                    prepend-icon="mdi-cake-variant"
                    v-model="newUser.birth_year"
                    :label="$t('signup.birthYear')"
                    type="number"
                    :min="birthYearMin"
                    :max="birthYearMax"
                    :rules="rulesBirthYear"
                    :hint="$t('signup.birthYearHint')"
                    persistent-hint
                ></v-text-field>
            </v-form>
            <v-alert v-if="addUserError" type="error">{{ addUserError }}</v-alert>
        </AppDialog>

        <!-- Batch Permissions Dialog -->
        <AppDialog
            v-model="showBatchPermissionDialog"
            type="action"
            :title="$t('admin.users.batch_permission_dialog_title')"
            max-width="360px"
            dismiss-icon
            :confirm-text="$t('admin.users.save')"
            :confirm-loading="savingBatchPermissions"
            @dismiss="closeBatchPermissionDialog"
            @confirm="submitBatchPermissions"
        >
            <div class="batch-permission-hint">{{ $t('admin.users.batch_permission_hint') }}</div>
            <v-checkbox
                v-for="perm in batchPermissions"
                :key="perm.name"
                v-model="perm.allow"
                :indeterminate="perm.mixed"
                :label="perm.text"
                dense
                hide-details
                class="batch-permission-checkbox"
                @change="perm.mixed = false"
            ></v-checkbox>
        </AppDialog>
    </v-card>
</template>

<script>
import ReadingStatsBanner from '~/components/ReadingStatsBanner.vue';
import ReadingRangeDialog from '~/components/ReadingRangeDialog.vue';
import {
    passwordRules,
    birthYearRules,
    checkPassword,
    ageFromBirthYear,
    BIRTH_YEAR_MIN,
    currentYear,
} from '~/utils/accountRules';

export default {
    components: { ReadingStatsBanner, ReadingRangeDialog },
    data: () => ({
        page: 1,
        items: [],
        total: 0,
        loading: true,
        expandedUserId: null,
        options: {},
        baseHeaders: [],
        permissions: [],
        selected: [],
        searchKeyword: "",
        showBatchPermissionDialog: false,
        savingBatchPermissions: false,
        batchPermissions: [],
        enableDownloadQuota: false,
        showAddUserDialog: false,
        addingUser: false,
        addUserError: "",
        // Reading range dialog
        savingReadingRange: false,
        readingRangeUserId: null,
        allowReadRangeSetting: false,
        // Download quota menu (open state & edit value live per-row on each item, see getDataFromApi)
        savingDownloadQuota: false,
        quotaMenuX: 0,
        quotaMenuY: 0,
        // Change username dialog
        showChangeUsernameDialog: false,
        changingUsername: false,
        changeUsernameUserId: null,
        changeUsernameError: "",
        changeUsername: { username: "", original: "" },
        // Change password dialog
        showChangePasswordDialog: false,
        changingPassword: false,
        changePasswordUserId: null,
        changePasswordError: "",
        changePassword: { password: "", password2: "" },
        // r10：年龄修正（管理员可补正注册时填错/历史未填的用户）
        showChangeAgeDialog: false,
        changeAgeUserId: null,
        changeAge: { value: "" },
        changeAgeError: "",
        changingAge: false,
        newUser: {
            username: "",
            password: "",
            password2: "",
            nickname: "",
            email: "",
            birth_year: ""
        },
        rules: {
            user: v => ( 20 >= v.length && v.length >= 3) || '3 ~ 20 字符',
            // 与后端 Reader.RE_USERNAME 一致：小写字母开头，只含小写字母/数字/下划线
            username: v => /^[a-z][a-z0-9_]{2,19}$/.test((v || '').trim().toLowerCase())
                || '3 ~ 20 位，小写字母开头，只能含小写字母、数字、下划线',
            pass: v => ( 20 >= v.length && v.length >= 6) || '6 ~ 20 字符',
            nick: v => v.length >= 2 || '最少2个字符',
            email: function (email) {
                var re = /^(([^<>()[\]\\.,;:\s@"]+(\.[^<>()[\]\\.,;:\s@"]+)*)|(".+"))@((\[[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\])|(([a-zA-Z\-0-9]+\.)+[a-zA-Z]{2,}))$/;
                return re.test(email) || "错误的邮箱格式";
            },
            downloadQuota: v => (Number.isInteger(v) && v >= -1 && v <= 1000) || '-1 ~ 1000 的整数',
        },
    }),
    created() {
        this.baseHeaders = [
            { text: this.$t('admin.users.id'), sortable: true, value: "id", width: 80 },
            { text: this.$t('admin.users.username'), sortable: true, value: "username" },
            { text: this.$t('admin.users.nickname'), sortable: false, value: "name" },
            { text: this.$t('admin.users.email'), sortable: true, value: "email" },
            // r10：年龄，管理员审核分组限额时看
            { text: this.$t('admin.users.age'), sortable: true, value: "age" },
            { text: this.$t('admin.users.total_reading_hours'), sortable: true, value: "total_reading_seconds" },
            { text: this.$t('admin.users.download_count'), sortable: true, value: "download_count" },
            { text: this.$t('admin.users.download_quota'), sortable: false, value: "download_quota" },
            { text: this.$t('admin.users.push_count'), sortable: true, value: "push_count" },
            { text: this.$t('admin.users.detail'), sortable: false, value: "detail" },
            { text: this.$t('admin.users.actions'), sortable: false, value: "actions" },
        ];

        this.permissions = [
            { code: "l", name: "can_login", text: this.$t('admin.users.login') },
            { code: "u", name: "can_upload", text: this.$t('admin.users.upload') },
            { code: "s", name: "can_save", text: this.$t('admin.users.download') },
            { code: "e", name: "can_edit", text: this.$t('admin.users.edit') },
            { code: "d", name: "can_delete", text: this.$t('admin.users.delete') },
            { code: "p", name: "can_push", text: this.$t('admin.users.push') },
            { code: "r", name: "can_read", text: this.$t('admin.users.read') },
        ];
    },
    watch: {
        options: {
            handler() {
                this.getDataFromApi();
            },
            deep: true,
        },
    },
    mounted() {
        this.getDataFromApi();
    },
    computed: {

        // r11：密码强度 / 出生年份规则需要 i18n，放 computed 才能跟随语言切换
        rulesPass() {
            return passwordRules((k) => this.$t(k));
        },
        rulesBirthYear() {
            return birthYearRules((k) => this.$t(k));
        },
        birthYearMin() {
            return BIRTH_YEAR_MIN;
        },
        birthYearMax() {
            return currentYear();
        },
        // 「改年龄」对话框里即时显示换算出的年龄，避免管理员填错年份
        changeAgePreview() {
            return ageFromBirthYear(this.changeAge.value);
        },
        // 当前登录管理员自己的 id（用于「不能删/不能取消自己的管理员」判断）
        currentUserId() {
            const u = this.$store && this.$store.state && this.$store.state.user;
            return u ? u.id : null;
        },
        pageCount: function () {
            return parseInt(this.total / 20);
        },
        expandedItems() {
            return this.items.filter((i) => i.id === this.expandedUserId);
        },
        headers() {
            return this.baseHeaders.filter((h) => h.value !== "download_quota" || this.enableDownloadQuota);
        },
        selectedIds() {
            return this.selected.map((u) => u.id);
        },
    },
    methods: {
        applySearch() {
            const keyword = (this.searchKeyword || "").trim().slice(0, 20);
            this.searchKeyword = keyword;
            if (this.options.page !== 1) {
                this.options.page = 1;
            } else {
                this.getDataFromApi();
            }
        },
        onSearchEnter(e) {
            if (e && e.isComposing) return;
            this.applySearch();
        },
        openBatchPermissionDialog() {
            if (!this.selected.length) return;
            const users = this.selected;
            this.batchPermissions = this.permissions.map((p) => {
                const allowedCount = users.filter((u) => u[p.name]).length;
                return {
                    name: p.name,
                    text: p.text,
                    allow: allowedCount > 0,
                    mixed: allowedCount > 0 && allowedCount < users.length,
                };
            });
            this.showBatchPermissionDialog = true;
        },
        closeBatchPermissionDialog() {
            this.showBatchPermissionDialog = false;
            this.batchPermissions = [];
        },
        submitBatchPermissions() {
            if (!this.selected.length || !this.batchPermissions.length) return;
            const permissions = {};
            this.batchPermissions.forEach((p) => {
                permissions[p.name] = p.allow;
            });
            this.savingBatchPermissions = true;
            this.$backend("/admin/users/batch_permissions", {
                body: JSON.stringify({ ids: this.selectedIds, permissions }),
                method: "POST",
            })
            .then((rsp) => {
                if (rsp.err !== "ok") {
                    this.$alert("error", rsp.msg);
                    return;
                }
                this.$alert("success", rsp.msg || this.$t('admin.users.batch_permission_save_ok'));
                this.closeBatchPermissionDialog();
                this.selected = [];
                this.getDataFromApi();
            })
            .finally(() => {
                this.savingBatchPermissions = false;
            });
        },
        splitDateTime(value) {
            if (!value) {
                return { date: "", time: "" };
            }
            const [date, time = ""] = value.split(" ");
            return { date, time };
        },
        toggleStatsDetail(item) {
            this.expandedUserId = this.expandedUserId === item.id ? null : item.id;
        },
        openReadingRangeDialog(item) {
            this.readingRangeUserId = item.id;
            this.$refs.readingRangeDialog.open({
                mode: item.read_limit || 0,
                categories: item.limit_categories || "",
                tags: item.limit_tags || "",
            });
        },
        saveReadingRange(range) {
            this.savingReadingRange = true;
            const payload = {
                id: this.readingRangeUserId,
                read_limit: range.mode,
                limit_categories: range.categories,
                limit_tags: range.tags,
            };
            this.$backend("/admin/users", {
                body: JSON.stringify(payload),
                method: "POST",
            })
            .then(rsp => {
                if (rsp.err !== "ok") {
                    this.$alert("error", rsp.msg);
                } else {
                    this.$alert("success", this.$t('admin.users.reading_range_save_ok'));
                    this.$refs.readingRangeDialog.close();
                    // Update local item to reflect saved state
                    const user = this.items.find(u => u.id === this.readingRangeUserId);
                    if (user) {
                        user.read_limit = payload.read_limit;
                        user.limit_categories = payload.limit_categories;
                        user.limit_tags = payload.limit_tags;
                    }
                }
            })
            .finally(() => { this.savingReadingRange = false; });
        },
        openDownloadQuotaMenu(item, event) {
            // 对话框右侧与按钮右侧对齐，顶部在按钮下方（对话框宽度对应 v-card 的 min-width="300"）
            const rect = event.currentTarget.getBoundingClientRect();
            this.quotaMenuX = rect.right - 300;
            this.quotaMenuY = rect.bottom;
            // 每次打开都重置为服务端当前值，避免上次未保存的修改残留
            item._quotaEditValue = item.download_daily_quota ?? -1;
            item._quotaMenuOpen = true;
            this.$nextTick(() => {
                const form = this.$refs['downloadQuotaForm-' + item.id];
                if (form) form.resetValidation();
            });
        },
        saveDownloadQuota(item) {
            const form = this.$refs['downloadQuotaForm-' + item.id];
            if (form && !form.validate()) return;
            this.savingDownloadQuota = true;
            this.$backend("/admin/users", {
                body: JSON.stringify({ id: item.id, download_daily_quota: item._quotaEditValue }),
                method: "POST",
            })
            .then(rsp => {
                if (rsp.err !== "ok") {
                    this.$alert("error", rsp.msg);
                } else {
                    this.$alert("success", this.$t('admin.users.download_quota_save_ok'));
                    item._quotaMenuOpen = false;
                    this.getDataFromApi();
                }
            })
            .finally(() => { this.savingDownloadQuota = false; });
        },
        validatePassword: function(v) {
            if ( v.length < 6 ) {
                return '最少6个字符';
            }
            return v == this.newUser.password || "密码不匹配";
        },
        openChangePasswordDialog(item) {
            this.changePasswordUserId = item.id;
            this.changePassword = { password: "", password2: "" };
            this.changePasswordError = "";
            this.showChangePasswordDialog = true;
            this.$nextTick(() => {
                if (this.$refs.changePasswordForm) this.$refs.changePasswordForm.resetValidation();
            });
        },
        closeChangePasswordDialog() {
            this.showChangePasswordDialog = false;
            this.changePasswordError = "";
            this.changePassword = { password: "", password2: "" };
            if (this.$refs.changePasswordForm) this.$refs.changePasswordForm.resetValidation();
        },
        validateChangePassword(v) {
            if (v.length < 6) return this.$t('signup.pwdTooShort');
            return v === this.changePassword.password || this.$t('admin.users.password_mismatch');
        },
        submitChangePassword() {
            if (!this.$refs.changePasswordForm.validate()) return;
            const pwdErr = checkPassword(this.changePassword.password, (k) => this.$t(k));
            if (pwdErr) {
                this.changePasswordError = pwdErr;
                return;
            }
            this.changingPassword = true;
            this.changePasswordError = "";
            this.$backend("/admin/users", {
                body: JSON.stringify({ id: this.changePasswordUserId, password: this.changePassword.password }),
                method: "POST",
            })
            .then(rsp => {
                if (rsp.err !== "ok") {
                    this.changePasswordError = rsp.msg;
                } else {
                    this.$alert("success", this.$t('admin.users.change_password_ok'));
                    this.closeChangePasswordDialog();
                }
            })
            .finally(() => { this.changingPassword = false; });
        },
        openChangeAgeDialog(item) {
            // 管理员行不可补填出生年份（菜单入口已有 v-if 拦着，这里是给
            // 列表「—」点击入口兜底；后端白名单同样会拦）。
            if (item.is_admin) return;
            this.changeAgeUserId = item.id;
            this.changeAge = { value: item.birth_year ? String(item.birth_year) : "" };
            this.changeAgeError = "";
            this.showChangeAgeDialog = true;
            this.$nextTick(() => {
                if (this.$refs.changeAgeForm) this.$refs.changeAgeForm.resetValidation();
            });
        },
        closeChangeAgeDialog() {
            this.showChangeAgeDialog = false;
            this.changeAgeError = "";
            this.changeAge = { value: "" };
            if (this.$refs.changeAgeForm) this.$refs.changeAgeForm.resetValidation();
        },
        submitChangeAge() {
            if (!this.$refs.changeAgeForm.validate()) return;
            this.changingAge = true;
            this.changeAgeError = "";
            const id = this.changeAgeUserId;
            this.$backend("/admin/users", {
                body: JSON.stringify({ id: id, birth_year: String(this.changeAge.value) }),
                method: "POST",
            })
            .then(rsp => {
                if (rsp.err !== "ok") {
                    this.changeAgeError = rsp.msg;
                } else {
                    const row = this.items.find(x => x.id === id);
                    if (row) {
                        row.birth_year = Number(this.changeAge.value);
                        row.age = ageFromBirthYear(row.birth_year);
                    }
                    this.$alert("success", this.$t('admin.users.change_age_ok'));
                    this.closeChangeAgeDialog();
                }
            })
            .finally(() => { this.changingAge = false; });
        },
        openChangeUsernameDialog(item) {
            this.changeUsernameUserId = item.id;
            this.changeUsername = { username: item.username || "", original: item.username || "" };
            this.changeUsernameError = "";
            this.showChangeUsernameDialog = true;
            this.$nextTick(() => {
                if (this.$refs.changeUsernameForm) this.$refs.changeUsernameForm.resetValidation();
            });
        },
        closeChangeUsernameDialog() {
            this.showChangeUsernameDialog = false;
            this.changeUsernameError = "";
            this.changeUsername = { username: "", original: "" };
            if (this.$refs.changeUsernameForm) this.$refs.changeUsernameForm.resetValidation();
        },
        submitChangeUsername() {
            if (!this.$refs.changeUsernameForm.validate()) return;
            const name = (this.changeUsername.username || "").trim().toLowerCase();
            if (name === this.changeUsername.original) {
                this.closeChangeUsernameDialog();
                return;
            }
            this.changingUsername = true;
            this.changeUsernameError = "";
            this.$backend("/admin/users", {
                body: JSON.stringify({ id: this.changeUsernameUserId, username: name }),
                method: "POST",
            })
                .then((rsp) => {
                    if (rsp.err !== "ok") {
                        this.changeUsernameError = rsp.msg || this.$t("message.operationFailed");
                    } else {
                        this.$alert("success", this.$t("admin.users.change_username_ok"));
                        this.closeChangeUsernameDialog();
                        this.getDataFromApi();
                    }
                })
                .catch(() => {
                    this.changeUsernameError = this.$t("message.operationFailed");
                })
                .finally(() => {
                    this.changingUsername = false;
                });
        },
        // §删除要二次确认§ 删除是物理删除（后端直接 delete 行），误点无法撤销。
        confirmDeleteUser(item) {
            const msg = this.$t("admin.users.delete_user_confirm", { name: item.username });
            if (!window.confirm(msg)) return;
            this.setuser(item.id, { delete: item.username });
            this.getDataFromApi();
        },
        closeAddUserDialog() {
            this.showAddUserDialog = false;
            this.addUserError = "";
            this.newUser = {
                username: "",
                password: "",
                password2: "",
                nickname: "",
                email: "",
                birth_year: ""
            };
            if (this.$refs.addUserForm) {
                this.$refs.addUserForm.resetValidation();
            }
        },
        addUser() {
            if (!this.$refs.addUserForm.validate()) {
                return false;
            }
            const pwdErr = checkPassword(this.newUser.password, (k) => this.$t(k));
            if (pwdErr) {
                this.addUserError = pwdErr;
                return false;
            }

            this.addingUser = true;
            this.addUserError = "";

            var data = new URLSearchParams();
            data.append('username', this.newUser.username);
            data.append('password', this.newUser.password);
            data.append('nickname', this.newUser.nickname);
            data.append('email', this.newUser.email);
            data.append('birth_year', String(this.newUser.birth_year));

            this.$backend('/user/new', {
                method: 'POST',
                body: data,
            })
            .then(rsp => {
                if (rsp.err != 'ok') {
                    this.addUserError = rsp.msg;
                } else {
                    this.closeAddUserDialog();
                    this.getDataFromApi(); // 刷新用户列表
                    this.$alert("success", rsp.msg || "用户添加成功");
                }
            })
            .finally(() => {
                this.addingUser = false;
            });
        },
        getDataFromApi() {
            this.loading = true;
            this.expandedUserId = null;
            const { sortBy, sortDesc, page, itemsPerPage } = this.options;

            var data = new URLSearchParams();
            if (page != undefined) {
                data.append("page", page);
            }
            if (sortBy != undefined) {
                data.append("sort", sortBy);
            }
            if (sortDesc != undefined) {
                data.append("desc", sortDesc);
            }
            if (itemsPerPage != undefined) {
                data.append("num", itemsPerPage);
            }
            if (this.searchKeyword) {
                data.append("search", this.searchKeyword);
            }
            this.$backend("/admin/users?" + data.toString())
                .then((rsp) => {
                    if (rsp.err != "ok") {
                        this.items = [];
                        this.total = 0;
                        alert(rsp.msg);
                        return false;
                    }
                    this.items = (rsp.users.items || []).map((u) => ({
                        ...u,
                        _quotaMenuOpen: false,
                        _quotaEditValue: u.download_daily_quota ?? -1,
                    }));
                    this.total = rsp.users.total;
                    this.allowReadRangeSetting = rsp.settings?.allow_read_range_setting || false;
                    this.enableDownloadQuota = rsp.settings?.enable_download_quota || false;
                })
                .finally(() => {
                    this.loading = false;
                });
        },
        setuser(uid, action) {
            action.id = uid;
            this.$backend("/admin/users", {
                body: JSON.stringify(action),
                method: "POST",
            }).then((rsp) => {
                if (rsp.err != "ok") {
                    this.$alert("error", rsp.msg);
                }
            });
        },
    },
};
</script>

<style scoped>
.v-application .v-btn.rounded-btn:not(.v-btn--round):not(.v-btn--icon) {
    border-radius: 6px !important;
}
.user-detail-banner {
    display: grid;
    grid-template-columns: 1fr 1fr;
    grid-template-rows: 1fr 1fr;
    gap: 12px;
    padding: 12px 16px;
    margin: 8px 0 16px;
}
.user-detail-label {
    font-size: 12px;
}
.user-detail-value {
    font-size: 14px;
    font-weight: 500;
}
.quota-input >>> .v-label {
    line-height: 1.2;
}
.quota-input >>> .v-input__control {
    margin-top: 12px;
}

/* 未填出生年份的「补填」入口。
   关键是把命中区撑满整个单元格：<a> 默认是 inline，只有文字那么宽
   （实测 12×20px），鼠标瞄不准 = 用户说的「点不动」。
   改成 inline-flex + min-height/min-width 铺满格子，点格子任意处都行。
   颜色用 currentColor / 继承 + opacity，亮色和暗色主题下都可见
   （第一版写死 rgba(0,0,0,…) 的边框和文字，暗色主题下隐形）。 */
.age-unset {
    display: inline-flex;
    align-items: center;
    justify-content: center;
    min-height: 32px;
    min-width: 64px;
    padding: 4px 10px;
    margin: -4px -10px;
    border: 1px dashed;
    border-radius: 4px;
    color: inherit !important;
    opacity: 0.6;
    font-size: 13px;
    text-decoration: none;
    cursor: pointer;
    user-select: none;
    transition: opacity 0.15s, background-color 0.15s;
}
.age-unset:hover {
    opacity: 1;
    background-color: rgba(128, 128, 128, 0.18);
}
.age-unset:active {
    background-color: rgba(128, 128, 128, 0.3);
.user-search-field {
    max-width: 260px;
    min-width: 200px;
}
.batch-selected-count {
    font-size: 13px;
    opacity: 0.7;
}
.batch-permission-hint {
    font-size: 12px;
    line-height: 1.4;
    opacity: 0.7;
    margin-bottom: 8px;
}
.batch-permission-checkbox {
    margin-top: 0;
}
.batch-permission-checkbox >>> .v-label {
    font-size: 14px;
}
</style>
